---
id: 139
slug: generate-missing-kikan-openapi-typescript-clients-unattended-and-qualify-shikigami-recovery
title: "Generate missing Kikan OpenAPI TypeScript clients unattended and qualify Shikigami recovery"
kind: exec-plan
created_at: 2026-11-28T19:44:57Z
intention: "intention_01m8hv0rexe0barsz6ze035ywp"
provenance:
  created_by:
    model: "gpt-6.2-astra"
    harness: "codex-cli"
    at: 2026-11-28T19:44:57Z
  revisions:
    - model: "gpt-6.2-sol"
      harness: "codex-cli"
      at: 2026-11-28T20:00:02Z
      mode: "implement"
      note: "Qualify tool-only runs and use the dedicated shinzui Kikan client recipe."
---

# Generate missing Kikan OpenAPI TypeScript clients unattended and qualify Shikigami recovery

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

An operator can preview which Kikan APIs lack a generated TypeScript client, then run the same campaign unattended. Each eligible API gets a private repository containing a client generated from an identifiable provider revision. Rerunning discovery explains what was created, skipped, failed or needs a decision. The first real client is the Shikigami API itself, if still eligible. Use the campaign to find and repair Shikigami bugs through the same commands the operator will use.

## Progress

- [x] M1. 2026-11-28. The stock flow ran with closed stdin and a stored declaration grant on disposable PostgreSQL. A missing grant produced zero marker writes. The child exited 0 and 17 on separate runs. Terminating the foreground launcher and driving workflow `98a3b561-4c7d-487c-8f87-ce63242ebace` again returned exit 0 and one ledger call.
- [x] M2. 2026-11-28. Read-only discovery reported 15 eligible surfaces, 25 without OpenAPI, one existing client, one ambiguity, one naming collision, and one review. It selected the Shikigami fallback, Hanmoto's declared `docs/openapi.json`, and Kotei's separate agent API. It skipped Kotei's public client at `91609942961d0523b55f64a54aed349bb6c4694d`. The disposable scan also skipped a nonstandard, cross-namespace embedded client.
- [x] M3. 2026-11-28. The closed-stdin Cabal fixture ran the dedicated Seihou recipe from provider revision `691410478a8a43daa493a945bd24503751417cfc`. It created one private bare destination, checked the generated client with Nix, Bun and an injected fetch, pushed `0530fbbb9be3202caf7f5318af482389244fcc14`, and resolved the registered Mori package. The second sweep reported `existing`.
- [x] M4. 2026-11-28. The public command fixture recovered the workflow UUID after a pre-launch failure and resumed the exact job after the scaffold, generation, final push and pre-registration boundaries. An overlapping sweep reported `busy`. A generator failure left a sibling free to finish and an unrelated remote untouched. Killing the disposable tool launcher produced one uncertain outcome under workflow `0d9f412e-0a86-4e19-990f-2e43a21d55ef` with one marker write on replay.
- [x] M5. 2026-11-28. The authorized Shikigami pilot used the timer launcher with a minimal environment and closed stdin. The private repository's tested HEAD was `45854da8e98707b5afe7f3d1eb7e86cd6c39b6f1`. The second scan reported `existing` for this exact client commit and for Kotei's public client at its original remote revision. The launchd example parses and the runbook documents setup and recovery.

## Surprises & Discoveries

The installed recipe resolved its inputs with stdin closed in a dry run. Its wrapper fixes the generator input to `openapi.yaml` and pushes a scaffold before the provider schema is installed. Repository existence alone would therefore misclassify an interrupted onboarding as a completed client.

The default agent CLI exits 0 for a workflow whose tool child exits 17. Its
human output carries the exit code. Machine callers now request a JSON result
and supply an ID they have already persisted. The legacy output and process
exit behavior remain compatible.

Seihou rejects an empty optional team override before generating a checkout. The
campaign uses an isolated Seihou configuration to keep the default team unset.
See FRIC-127 in docs/friction-log/.

Mori registry output expands a registered `apiSource.specPath` under the
consuming checkout. The first disposable second sweep reported a review even
though registration succeeded. Discovery normalizes that path to the original
provider-relative value. See FRIC-128 in docs/friction-log/.

A nested Haskell process on macOS failed with `Bad file descriptor` when a
launcher physically closed fd 0 and the child requested the same operation
again. Campaign subprocesses receive valid stdin that immediately yields EOF.
The disposable proxy fixture fails before this fix and passes with it.

## Decision Log

2026-11-28. Use the stock `run-declared-tool` flow once per API, with the declaration granted on a stable campaign checkout. This gives independent journals and failures while allowing the destination repository to come into existence during the run. Keep portfolio selection, Seihou invocation and publication in a campaign executable outside the kernel.

2026-11-28. Limit this campaign to initial onboarding. A new source revision on an API with a verified client is a skip. Package release, npm publication and continuous client regeneration have different completion conditions.

2026-11-28. Use the dedicated Kikan recipe to fix the GitHub owner to
`shinzui` and visibility to private. It composes the generic scaffold in the
same registry and leaves package release outside this campaign.
[Kikan recipe](mori://shinzui/seihou-modules/templates/kikan-openapi-typescript-client-repo)

## Outcomes & Retrospective

The disposable qualification ran the real recipe and client checks. The fixture
provider had no API declaration. Mori accepted the explicit source project and
spec path in the client metadata, and discovery recognized the published
result.

The authorized live sweep ran from a minimal launchd-style environment with
stdin closed. It rejected the original immutable job ID after the provider
published a new HEAD. The refreshed job pinned
`5a24c2ecc20b40b27d10ab3916afc68b6d42f41b` and ran as workflow
`50b60742-da81-40dc-8d09-2dccc2b10f62`. Seihou pushed scaffold
`cd7a396581c3f2863df6efe2d5619826a61eb42f`. The campaign installed dependencies,
generated the client, and passed the generated project's checks before it
pushed `45854da8e98707b5afe7f3d1eb7e86cd6c39b6f1` to the private GitHub
destination. The remote HEAD matched the tested commit. A second check of
that commit passed the injected-fetch test for `GET /health/live`. Mori
registration resolved the client package, and the ledger showed one admitted
tool call with exit 0.
[Mori client package](mori://shinzui/shikigami-ts-client/packages/shikigami-ts-client)

The second scan classified the new client as `existing` at its tested commit.
The Kotei public client's remote HEAD was
`91609942961d0523b55f64a54aed349bb6c4694d` before and after the pilot.
[Mori Kotei client package](mori://shinzui/kotei-ts-client/packages/kotei-ts-client)

The tested Seihou recipe was installed from local registry commit
`a3719ec`. Publishing that registry revision and installing the LaunchAgent
are pending. The operator runbook includes the launcher, environment and timer
configuration. The pilot's receipt, ledger and check logs are in
`~/.local/state/shikigami/openapi-client-campaign-pilot.W9Zgg0`.
[Seihou recipe](mori://shinzui/seihou-modules/templates/kikan-openapi-typescript-client-repo)
[Campaign runbook](../operations/openapi-client-campaign.md)

The agent suite passed 43 tests. The focused PostgreSQL suite passed the
declared-tool replay test, the campaign suite passed all three tests including
its public-command qualification, and the v1 API baseline passed all 19
surface checks. The strict friction-log validation also passed after correcting
the previously invalid impact value on FRIC-126.

FRIC-127 was accepted with the dedicated Seihou configuration. FRIC-128 was
accepted with normalization at the Mori registry read boundary.

## Context and Orientation

Mori is the project registry. The Kikan umbrella identifies the providers to consider. Read provider descriptors for named APIs and spec paths, and client descriptors for TypeScript packages whose `apiSource` identifies a provider and optionally an API. Those declarations are incomplete in the current portfolio. This repository has an empty `apis` list, a current schema at `docs/api/openapi.json` and a historical copy at `api-baseline/frozen/openapi.json`. Hanmoto uses `docs/openapi.json` relative to its project root. Kotei's client declares its provider and refreshes from `docs/api/openapi.json`; its provider also carries a separate agent schema. The two cross-project schema file paths here use their owning project identities pending artifact-level URIs. [Kikan](mori://shinzui/kikan) · [Hanmoto](mori://shinzui/hanmoto) · [Kotei](mori://shinzui/kotei) · [Kotei client package](mori://shinzui/kotei-ts-client/packages/kotei-ts-client)

Seihou's generic recipe creates a directory, runs the client and Git modules there, creates a GitHub repository and pushes. Its invocation directory holds a separate wrapper manifest. The client module provides Orval, a generator for typed HTTP calls, a Bun lockfile workflow and Nix development commands. Its seeded tests and README refer to example widget operations. Both runtime and compile-time examples need adapting. [Repository recipe](mori://shinzui/seihou-modules/templates/openapi-typescript-client-repo) · [Client module](mori://shinzui/seihou-modules/templates/openapi-typescript-client)

A Shikigami declaration names a flow, principal and allowed CLI tool. A grant authorizes that declaration for a particular checkout. The journal retains outcomes under a workflow ID so the operator can resume the same run. Follow the existing local grants and durable tool contracts. Keep reusable runtime fixes with their owners and this campaign in a declaration plus a tool. The v1 compatibility gate applies to public changes. [Local grants, ADR 124](../adr/0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md) · [Declared tools, ADR 127](../adr/0127-declared-tools-carry-their-authority-and-reach-each-host-through-one-decision.md) · [Extension mechanisms, ADR 128](../adr/0128-playbooks-are-the-default-extension-mechanism.md) · [Kernel ownership, ADR 129](../adr/0129-the-kernel-owns-primitives-and-use-cases-ship-as-declarations-or-packs.md) · [Compatibility, ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)

## Plan of Work

### M1. Qualify the unattended entry point before writing onboarding logic

Add the declaration under `agents/campaigns/openapi-clients/agent.dhall`, using `schema/Agent.dhall`, an explicit principal, `A.Behavior.Flow { name = "run-declared-tool" }` and one CLI tool with the external-effect class `IrreversibleEmission`. Its only accepted command shape is `apply JOB_ID`. The executable validates that exact arity and resolves the ID against locally recorded jobs. Start with a fixture executable that writes a counted marker. Run the public CLI against a migrated disposable PostgreSQL database, a temporary campaign Git checkout and isolated local grants. Capture the workflow ID, structured tool result, child exit and ledger. Exercise a missing grant, a valid grant, exit 17, and interruption followed by resume. Assert zero executions after refusal and one effect after a successful resume.

Two source findings guide this test. In `shikigami-agent/src/Shikigami/Agent/Command/Doctor.hs`, explicit declarations are added to the routine inventory, and a stub provider contributes a failing global check. In `shikigami-core/local-host/Shikigami/DeclaredTool/Local.hs`, a process exiting 17 settles as `ToolCompleted` with its exit code. A finished process can legitimately have failed its task. Reproduce the operator-facing behavior with a tool-only declaration and no model credentials. Make it possible to check just this job's prerequisites while retaining the general doctor's inventory diagnostics. Consume the child exit and terminal status explicitly. Preserve existing probe behavior and the v1 CLI contract. Where the existing public path cannot expose a reliable result or resume handle, add the smallest compatible interface and test its existing callers. An unavailable runtime binary on PATH is a setup finding until reproduced in the supported launch environment.

### M2. Discover jobs from provider and client evidence

Create a small Haskell campaign package under `tools/openapi-client-campaign/` and register it in `cabal.project`. Implement the read-only `discover` command first. Walk the qualified dependencies of the Kikan umbrella using Mori. For each available checkout select a published provider commit and read the descriptor and tracked source at that revision. Prefer a declared spec. Fall back to unambiguous tracked service schemas, including the Hanmoto layout. Validate the OpenAPI document and exclude templates, examples, tests and frozen baselines. Retain an explicit API key for each service surface. If a provider has several plausible surfaces, use a checked-in mapping with evidence or report it for review.

Build the reverse client inventory across namespaces, including embedded packages and known clients with nonstandard names. Correlate TypeScript language, client package kind, source and API identity, and generated files or generator configuration. Compare both local targets and configured GitHub destinations. A missing checkout, denied remote lookup, name collision or partial coverage earns its own disposition. A matching name by itself is insufficient. A known job with a partial scaffold belongs in recovery. An unrelated, externally created scaffold stays untouched. Emit evidence and a reason for every disposition. Demonstrate the Shikigami fallback, the Kotei public API skip, separate handling of Kotei's agent schema, and a fixture for an embedded client.

### M3. Generate and prove one client

Persist the immutable job before any external write. Include provider URI, API key, full commit, schema path, input blob identities, target owner/name, private visibility and client root. Default to the shinzui owner and a service-specific client name for the pilot. Each job gets a stable staging directory and a persistent client checkout outside ephemeral run worktrees. Invoke `kikan-openapi-typescript-client-repo` from staging, using an argument array and all required variables. Copy the pinned schema and its transitive repository-local references while preserving relative resolution. An unsupported external reference gets a diagnostic before repository creation. Keep source provenance in the client and populate its Mori source metadata. When a provider lacks an API declaration, investigate the actual validation/registration result and report or repair the provider metadata under its owner's scope.

Replace the widget fixtures with a deterministic compile-time and runtime smoke check against an actual operation and injected fetch. Verify method, path and a representative response without calling the live service. Update the generated README example. Run the generated project's installation, generation and checks. Commit the schema snapshot, provenance, source, tests and lockfile, push the verified revision, then validate and register from the persistent checkout. Acceptance compares the remote commit with the tested tree, imports and exercises the generated client, and resolves the resulting Mori package. Use real Git, Seihou and the generated toolchain with a local bare remote and a GitHub CLI stand-in for the fixture. Exercise registration against an isolated registry. Keep stand-ins confined to the test environment.

### M4. Use failures to repair Shikigami and make retries safe

Implement durable campaign receipts for externally visible effects and use Shikigami's journal for execution. Obtain an exclusive claim keyed by destination across invocations and source revisions. Before retrying, reconcile the receipt, current checkout, remote and registration. Associate every admitted run with its workflow ID. Test launcher death before that association is persisted. A subsequent scan must recover the job identity and prove whether an earlier invocation owns it before another create can occur.

In the isolated fixture, interrupt after the scaffold push, after generation, after the final push, and before registration. Exercise concurrent scans, loss of the tool launcher, a closed terminal, a failing generator, a denied grant and an unrelated remote under the expected name. Drive all cases through the declaration with closed stdin. A successful replay produces one client and one verified final commit. A failed or uncertain attempt remains visible with evidence. A sibling job still finishes. For each actual runtime defect, record the smallest failing invocation, workflow ID and ledger, reduce it to an owning Haskell regression, fix Shikigami, and rerun the original scenario. Keep registry, recipe and provider failures attributed to their owners. A manual completion of a failed job cannot count as unattended qualification.

### M5. Qualify the pilot and the recurring launcher

Ship the operator runbook in `docs/operations/openapi-client-campaign.md`. Document cold setup, discovery, the one-time grant, a one-shot `sweep` command, a user-level macOS launchd timer example, the runtime environment it needs, and how to inspect and resume a job. A sweep persists discovery, starts or resumes independent jobs, emits a per-API summary, and exits nonzero for actionable failures after processing the rest. Check the timer's execution environment with stdin closed and the interactive shell absent.

Run read-only discovery over the real portfolio. After the operator authorizes the named live destination, run a one-API pilot for Shikigami, or use the next confirmed missing API if another client already covers it. Use the same unattended entry point as the timer. Record provider and client commits, tests, remote visibility, source registration, workflow ID and the second scan's skip. Check the existing Kotei public client remains at its prior remote commit. Record live evidence separately from the disposable fixture, and leave any unapproved remote writes or timer installation pending with their exact scope.

## Concrete Steps

From the Shikigami repository root, inspect the inputs before implementing the commands below. The first command should list Kikan's dependencies and the second should show the local API declarations. The third resolves the actual recipe checkout.

```bash
mori registry show shinzui/kikan --full --json | jq '.dependencies'
mori show --full --json | jq '.apis'
mori path mori://shinzui/seihou-modules/templates/kikan-openapi-typescript-client-repo
seihou list | rg 'openapi-typescript-client'
```

Enter `nix develop`, start the repository's PostgreSQL service with `process-compose up` in its own terminal, and use an isolated migrated database for qualification. Build the local CLIs and new campaign executable. Put their Cabal binary directories on PATH in both the test harness and the timer environment. The following is the intended operator interface once implemented. `discover` prints the portfolio assessment. `sweep --only` admits the selected job, while a plain `sweep` processes all eligible jobs within the configured campaign scope.

```bash
cabal build exe:shikigami-agent-run exe:shikigami-local exe:openapi-client-campaign
export PATH="$(dirname "$(cabal list-bin exe:shikigami-agent-run)"):$PATH"
export PATH="$(dirname "$(cabal list-bin exe:shikigami-local)"):$PATH"
export PATH="$(dirname "$(cabal list-bin exe:openapi-client-campaign)"):$PATH"
declaration=agents/campaigns/openapi-clients/agent.dhall
campaign_repo=mori://shinzui/shikigami
openapi-client-campaign discover --json
shikigami-local grant "$declaration" --in "$campaign_repo" --placement separate-worktree
openapi-client-campaign sweep --only "$job_id" --json </dev/null
shikigami-local ledger --run "$workflow_id"
```

Use the job ID emitted by discovery and the workflow ID reported by the sweep. Internally the sweep sends the following payload using the documented CLI. Prefer the machine-readable result and the campaign receipt for automation. The durable resume command uses the original declaration and tier. [Declared tool operation](../user/declared-tools.md) · [Local runs](../user/local-operator.md)

```bash
jq -nc --arg id "$job_id" '{tool:"openapi-client-campaign",args:["apply",$id],deadlineMinutes:45}' |
  shikigami-agent-run --set trust.tier=local-operator --no-confirm \
    --agent "$declaration" --workspace "$campaign_repo" --payload -
shikigami-agent-run --set trust.tier=local-operator --no-confirm \
  --agent "$declaration" --resume "$workflow_id"
```

## Validation and Acceptance

Make the campaign package's native test suite runnable as `cabal test openapi-client-campaign:test:campaign-test`. Include the public-command fixture with real generated output. Its pass report must identify the provider revision, one creation, one final push, one registered source, zero writes for existing or ambiguous targets and the result of the second sweep. Run the checks below from the Shikigami root, with the test database configured. From the generated client root run the three Nix commands separately so the failing phase is visible.

```bash
cabal test shikigami-agent:test:shikigami-agent-test openapi-client-campaign:test:campaign-test
cabal test shikigami-core:test:shikigami-core-postgres-test --test-options='-p /declared-tool/'
just api-baseline
```

```bash
nix develop -c just install
nix develop -c just generate
nix develop -c just check
```

The specific Shikigami regression must fail on its pre-fix revision and pass on its fixed revision. Retain normal results for a successful tool, a nonzero probe and a model-using declaration in the affected suites. Changes to any workflow body under `shikigami-core/src/Shikigami/Agent/` or `shikigami-core/src/Shikigami/Flow/` follow the durable workflow rules, including a declared patch or new workflow name where required, replay of earlier history, and `just keiro-gate`. [Workflow versioning](../workflow-versioning.md)

## Idempotence and Recovery

A job ID identifies an immutable input. The destination claim identifies the one repository all jobs for that API would write. Keep both in persistent operator state across timer ticks. Record what was intended before each externally visible write. On restart verify what actually happened using the exact remote identity, source metadata, commit ancestry and expected tree. A known scaffold may resume from the pinned revision. A tested commit already on the remote may proceed directly to registration. A conflicting remote, diverged local edits or uncertain ownership pauses that job with an inspectable reason. Use normal fast-forward pushes and retain partial checkouts. A Shikigami `uncertain` result requires reconciliation before a fresh attempt. Stop future sweeps by unloading the timer. Existing client repositories and their evidence remain available for inspection.

## Interfaces and Dependencies

The campaign executable owns `discover`, `sweep` and `apply JOB_ID`. Store one receipt per immutable job with its disposition, last observed effect, source and destination evidence, run ID when known, and actionable error. Use an atomic persistent store with uniqueness and recovery for each destination claim. The grant applies to a fixed campaign checkout. The helper enforces the configured owner, client root and job inventory because a local-operator subprocess inherits its operator's environment. Pass identifiers, never credentials, in the job payload and ledger. Use the existing Mori, Seihou, Git, GitHub CLI, Nix, Bun and Just entry points. Inspect their registered sources with Mori before changing integration assumptions.

The stock flow is in `shikigami-core/src/Shikigami/Flow/Builtin.hs`. Admission and grants are in `shikigami-agent/src/Shikigami/Agent/Trust.hs`, foreground drive and resume in `shikigami-agent/src/Shikigami/Agent/Command/AgentRun.hs`, and child outcomes in `shikigami-core/src/Shikigami/DeclaredTool/Workflow.hs`. Existing replay coverage in `shikigami-core/test-postgres/Shikigami/DeclaredToolFlowSpec.hs` uses a counting runner. The new fixture complements it by running the actual CLI and observing the repository effects.
