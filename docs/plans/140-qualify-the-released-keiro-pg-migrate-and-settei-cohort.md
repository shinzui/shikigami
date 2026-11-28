---
id: 140
slug: qualify-the-released-keiro-pg-migrate-and-settei-cohort
title: "Qualify the released Keiro, pg-migrate and Settei cohort"
kind: exec-plan
created_at: 2026-11-28T20:16:18Z
intention: "intention_01m8hwr35aemgrffz6c2r14k3f"
master_plan: "docs/masterplans/23-upgrade-keiro-pg-migrate-and-settei-and-expose-shikigami-operations-to-keiro-ui.md"
provenance:
  created_by:
    model: "gpt-6.2-astra"
    harness: "codex-cli"
    at: 2026-11-28T20:16:18Z
  revisions:
    - model: "gpt-6.2-sol"
      harness: "codex-cli"
      at: 2026-11-28T21:39:16Z
      mode: "implement"
      note: "Qualify the released cohort and populated upgrade"
---

# Qualify the released Keiro, pg-migrate and Settei cohort

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).

## Purpose / Big Picture

An operator can upgrade a populated Shikigami database and run the same application on the latest released Keiro with Settei's checked configuration dispatch. The proof is an old timer or workflow surviving migration, a second migration applying nothing, configuration diagnostics running offline, and the deployed roles serving work from one reproducible build.

## Progress

- [x] The staged runtime solve selects Keiro and Kioku with matching DSL tools and the existing pg-migrate, Baikai Agent and Settei pins.
- [x] Migrated source, generated modules, packaged roles and the existing inspection and workflow gates pass on the staged runtime.
- [x] Fresh and populated databases pass migration verification and repeat apply, and the upgraded roles advance the retained timer and serve its companion aggregate display.
- [ ] The later Settei stage resolves against a published compatible Baikai Agent release and qualifies checked diagnostics across the application, client and launch entry points.

2026-11-28 — Captured the pre-upgrade witness on arm64 macOS with GHC 9.12.4 and PostgreSQL 18.6 from `3adef3b582b1e28868633c88e038396ed5233398`. The old roles applied 122 migrations across all five components. The old server accepted the objective create fixture from `tests/hurl/objectives.hurl`. Its authenticated `ObjectiveLifecycle` list and show returned the same instance and the show exposed only the objective ID and revision in its folded state. The old scheduler armed a pending `heartbeat` timer using `tests/hurl/agents/heartbeat.dhall`. A custom-format PostgreSQL dump restored both witnesses and reproduced the complete migration ledger byte for byte. The dump, ledger CSV and fixture JSON are in `~/.local/state/shikigami/qualification/masterplan-23.zNd0Fx/` on the qualification host. The dump SHA-256 is `72338d7ab95f287bd1c554230a6bd744bbc13e073e62b88d7f2e994e61586d8d`.

The runtime-first solve resolves Keiro 0.26.0.0 and Kioku 0.14.0.0 with pg-migrate 1.2.0.0. The Baikai Agent 0.2.0.4 and Settei 0.2.0.0 pins remain in use for this stage. Qualify the runtime and composed database migration independently. Run the Settei blueprint and checked-diagnostics acceptance after a published Baikai Agent revision or release admits Settei 0.3.

Fresh and restored PostgreSQL 18.6 databases passed `plan`, `up`, `status`, `verify-schema` and repeat apply on the candidate migration executable. The restored ledger retained all 122 prior entries and their checksums. Kiroku `0017` and Keiro `0033` were the only additions. The fresh and upgraded ledgers matched and repeat apply added zero entries. The upgraded scheduler advanced the retained timer from scheduled to fired with null trace context. The upgraded server returned its original redacted aggregate display apart from the observation timestamp. The 0.26 DSL check passed with language 6, and its diff against the pre-upgrade source was replay-neutral.

`cabal build all --enable-tests`, `just keiro-gate`, `just api-baseline`, `mori validate` and the Hurl contract passed. All 25 inspection cases passed, including authentication, restricted reads and the bounded native WebSocket feeds. Seihou recorded nine receipts for the manually applied Kioku and entailed runtime edges. Shikigami uses upstream worker configuration defaults and keeps its existing application-owned aggregate display allowlists. The DSL's emitted inspector catalog is compiled as an internal module. Child 141 owns the topology mount.

The frozen role build succeeded for server, worker, scheduler and migrate on arm64 macOS. The packaged migration role upgraded a second restored copy and passed verification and repeat apply. Outside the checkout, the packaged server returned the redacted aggregate display, the packaged scheduler advanced the original timer, and the packaged worker completed the job it enqueued. Evidence is stored alongside the backup. The operator sequence is in the [Keiro 0.26 rollout runbook](../operations/keiro-0.26-rollout.md).

The full suite passed with `TASTY_NUM_THREADS=2 cabal test all -j1 --keep-going --test-show-details=direct`. The watchdog regression refreshed its historical acceptance artifact during the run. The new output was retained with this rehearsal and the historical artifact was restored. [FRIC-65](../friction-log/65-full-worker-suite-rewrites-another-plan-s-retained-acceptance-evidence.md).

## Surprises & Discoveries

Hackage reports 1.2.0.0 for each of the four pg-migrate packages pinned in `cabal.project`. The upstream tag is `v1.2.0.0`. Keiro 0.26's published migration library accepts that version. A published Kioku upgrade is required because the current Kioku core bounds Keiro to 0.22.

The 2026-11-28 Cabal dry run rejected the pinned Baikai Agent 0.2.0.4. A second dry run with only Baikai Agent 0.3.0.0 and Settei 0.3.0.0 reproduced the same conflict. Both versions declare `^>=0.2` for `settei`, `settei-env`, `settei-kdl` and `settei-optparse-applicative`. Hackage lists only descriptor revision zero for both releases. `Shikigami.Agent.Command.Launch` passes the shared Settei environment snapshot into Baikai's unattended runner. [FRIC-129](../friction-log/129-published-baikai-agent-limits-shikigami-to-settei-0-2.md) · [Baikai Agent](mori://shinzui/baikai/packages/baikai-agent).

The base migration binary applied `0053-execution-instance-liveness`, but its compiled verification snapshot omitted the migration's ten objects. The native migration smoke fixture regenerated the application snapshot from PostgreSQL, preserving migration SQL and ledger identities. After rebuilding, `shikigami-migrate verify-schema` passed on the restored database. All 20 migration tests passed, including repeat apply and drift detection. The old inspection host returned the same restored aggregate display apart from the snapshot observation timestamp.

The stock Hurl fixture expected a Kikan-only output from its disabled agent. Runtime qualification keeps that agent in the stock catalog with a declaration the stock server can load. Default test concurrency also exceeded the local decision-provider deadlines during the cold role build. A bounded retry passed all 817 core cases. [FRIC-130](../friction-log/130-concurrent-cold-packaging-starves-timing-sensitive-core-fixtures.md).

## Decision Log

2026-11-28 — Use a single committed solve and freeze the tested source closure. Source adaptations can be reviewed incrementally while all delivered executables use the same runtime, schema and compiler.

2026-11-28 — Split release qualification into a Keiro runtime stage and a Baikai/Settei configuration stage. Each delivered stage owns a single solved and frozen closure.

## Outcomes & Retrospective

The runtime stage is qualified on arm64 macOS. The source and frozen packages agree on Keiro 0.26 and its companion versions. Fresh provisioning, a populated upgrade and a real run from a retained timer passed. The concurrency workaround in FRIC-130 is accepted for cold qualification runs. FRIC-129 remains open for the Baikai/Settei stage.

## Context and Orientation

Work from the repository root. A cohort is the set of library, generator and tool versions built together. The dated Hackage index and exact constraints are in `cabal.project`, direct bounds are in individual package and pack Cabal files, and `mori.dhall` describes package dependencies. The old index is 2026-11-12. `domain/shikigami.keiro-workspace` drives checked-in generated modules under `shikigami-core/src`. The migration executable embeds the combined PGMQ, Kiroku, Keiro, Kioku and Shikigami plans. The pg-migrate *ledger* records each applied migration's identity and checksum.

On 2026-11-28 the eight Keiro packages (keiro, core, DSL, migrations, ops, ops-http, pgmq, test-support) were all published at 0.26.0.0 and the upstream core tag was `keiro-0.26.0.0`. The application's four Settei packages (core package `settei`, env, yaml, optparse-applicative) were at 0.3.0.0, tag `v0.3.0.0`. The pg-migrate core, CLI, embed and import-codd packages were current at 1.2.0.0. Kioku core 0.14.0.0, tag `v0.14.0.0`, accepts Keiro 0.26 and requires Kiroku Store 0.13.0.2 or compatible. Shikigami pins Kioku API, core and migrations together at 0.12.0.2 today. [Keiro](mori://shinzui/keiro/packages/keiro) · [Kioku](mori://shinzui/kioku/packages/kioku-core) · [Settei](mori://shinzui/settei/packages/settei) · [pg-migrate](mori://shinzui/pg-migrate/packages/pg-migrate).

One Settei declaration serves the application roles. The standalone client and launch command also dispatch diagnostics. The migration executable reads `DATABASE_URL` and calls the released pg-migrate CLI. The shipped v1 compatibility policy supersedes older first-release exceptions. Follow the workflow patch rules if a durable body must change. Preserve the bounded, authenticated inspection host during this upgrade. [Configuration boundary](../adr/0032-the-migration-cli-keeps-a-dedicated-configuration-boundary.md) · [Frozen closure](../adr/0039-deployment-roles-share-a-frozen-cabal-source-closure.md) · [Inspection](../adr/0071-first-release-inspection-is-an-isolated-administrative-runtime.md) · [v1 compatibility](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md) · [Workflow versioning](../workflow-versioning.md).

## Plan of Work

**1. Establish the release and the pre-upgrade witness.** Use a clean detached worktree at the actual starting commit if the shared checkout contains unrelated work. Record this ref as the comparison base. Use the existing migration binary on a disposable PostgreSQL database with PGMQ, seed a historical timer/workflow and one of the six allowlisted aggregate displays, capture its stored stream, list membership and folded output, and retain a restorable snapshot for rehearsal. Use the same application seed with the new host. Retain only non-secret fixture data.

Recheck registry versions and upstream tags before setting bounds. Move the index-state to a fixed timestamp admitting the selected publications. Update the constrained packages, tests, packs and Mori entries together, including compatible Kiroku, Shibuya, adapters, PGMQ and Kioku versions required by published descriptors. Review the existing narrow TLS exceptions against the selected packages. Preserve unrelated Git pins and compiler/flag choices. Check every package in the resolved plan including the build-only DSL. A real conflict requires the solver's rejecting package and bound and a compatible release before proceeding.

**2. Migrate the sources.** Use the release blueprints in a clean implementation worktree after the new dry-run solve. Install the Keiro, Kioku, Kiroku and adapter edge providers and preview the edge sequence. Kioku's two edges entail Keiro 0.22→0.23, 0.23→0.24, 0.24→0.25 and 0.25.1→0.26. Their upstream edges run first. Review the receipt for each edge and its actual diff, including concrete evidence for an inapplicable edge. Source edits must account for the intermediate 0.24 ops page/hooks and exhaustive matches, 0.25 timer/tracing records and Shibuya worker configuration, and 0.26 topology command/read classification. Preserve existing trace context on reschedule and released compatibility with old rows. Regenerate with the new DSL, preserving application-owned holes and language policy. Include emitted component declarations even when upgrading the generated conformance package is needed to bootstrap the solve. Child 141 installs and exposes the actual topology.

After the runtime stage, apply Settei's 0.2→0.3 blueprint once Baikai Agent publishes compatible bounds. Review every dispatch in `shikigami-core/src/Shikigami/App/Config/Load.hs`, `shikigami-client/src/Shikigami/Client/Config.hs` and `shikigami-agent/src/Shikigami/Agent/Command/Launch.hs`, including launch preview and pack settings. Use `prepareDiagnostic` and the returned token for the same invocation. Static schema/contract modes must finish before runtime file or credential reads. Build contract output only from the actual declaration and bindings, or use the upstream explicit unavailable result for an unsupported entry point. Only `DiagnosticContinue` permits startup. Preserve precedence, redaction, exit codes and streams on failure. Update matching CLI baselines under their owning policy.

**3. Prove deployment behavior.** Follow the migration and service-role routes in [the previous rollout runbook](../operations/keiro-0.22-rollout.md) with a new disposable database and a restored pre-upgrade snapshot. Stop writers before applying. Capture per-component status, old and new checksums and retained fixture identity. From a complete 0.22 framework baseline expect Kiroku 0017 and Keiro 0033, with all application-owned and external components accounted for separately. Verify before restarting new workers. Exercise the historical timer or workflow and inspection witness. Update the current rollout instructions with the verified sequence and rollback boundary. Export the successful Cabal plan and revised descriptor archive using [the qualification tooling](../../tools/qualification/README.md) and build the actual role outputs.

## Concrete Steps

From the repository root, enter `nix develop`. Check the Hackage manifests and remote tags again, including used siblings when changing bounds. These examples use the canonical owners above.

```bash
for package in keiro settei pg-migrate kioku-core; do
  curl -fsSL "https://hackage.haskell.org/package/$package.json"
done
git ls-remote --tags https://github.com/shinzui/keiro.git 'keiro-[0-9]*'
git ls-remote --tags https://github.com/shinzui/settei.git 'v*'
git ls-remote --tags https://github.com/shinzui/pg-migrate.git 'v*'
git ls-remote --tags https://github.com/shinzui/kioku.git 'v*'
cabal update
```

After adjusting the descriptors and index-state, resolve the new graph. If a stale generated conformance descriptor prevents the first solve, run the target DSL in an isolated tool project to regenerate from the same workspace, then repeat the normal project solve.

```bash
cabal build all --dry-run --enable-tests
jq -r '."install-plan"[] | select(."pkg-name" | test("^(keiro|kioku|settei|pg-migrate)(-|$)")) | [."pkg-name", ."pkg-version"] | @tsv' dist-newstyle/cache/plan.json | sort -u
seihou install https://github.com/shinzui/keiro.git --module keiro-upgrade
seihou install https://github.com/shinzui/kiroku.git --module kiroku-upgrade --module shibuya-kiroku-adapter-upgrade
seihou install https://github.com/shinzui/shibuya-pgmq-adapter.git --module shibuya-pgmq-adapter-upgrade
seihou install https://github.com/shinzui/kioku.git --module kioku-upgrade
seihou agent --debug migrate kioku-upgrade --from 0.12.0.2 --to 0.14.0.0
seihou agent migrate kioku-upgrade --from 0.12.0.2 --to 0.14.0.0
cabal run -v0 keiro-dsl -- scaffold domain/shikigami.keiro-workspace --out shikigami-core/src
cabal build all --enable-tests
```

The runtime-first output should show 0.26.0.0 for the eight Keiro packages, 0.14.0.0 for the embedded Kioku family, 0.2.0.0 for the used Settei packages and 1.2.0.0 for the pg-migrate family. After a compatible Baikai Agent release, install and run the Settei blueprint for 0.3.0.0. Adjust the recorded expectations and blueprint windows together if a newer verified release exists at implementation.

## Validation and Acceptance

Run from the repository root inside the development shell. Set `UPGRADE_BASE` to the saved pre-upgrade commit. Stage or commit the intentional generated files before the scaffold freshness check. Use disposable databases for all PostgreSQL tests.

```bash
just keiro-gate "$UPGRADE_BASE"
just api-baseline
mori validate
cabal test all -j1 --test-show-details=direct
bash tests/hurl/run.sh
nix build --no-link .#shikigami-server .#shikigami-worker .#shikigami-migrate
```

For the later Settei stage, use the actual role executables to request `--describe-config-json` and `--deployment-contract-json` separately with a missing config file and absent credentials. Check schema/contract JSON or the documented unavailable-contract response, output stream and exit code. Exercise invalid configuration and a successful normal run. Include all three independent loaders in native tests. Use a sentinel secret to verify redaction. No diagnostic run may connect to PostgreSQL, start workers or execute a launch.

With `DATABASE_URL` pointing to each disposable rehearsal database, run the candidate `shikigami-migrate plan`, `up`, `status`, `verify-schema` and `up` again. The restored ledger retains all prior IDs/checksums, only new migrations apply, schema verification passes, the second apply adds zero entries, and the application read-model registry is reconciled. Verify the retained timer/workflow can progress and the previous inspection fixture reads correctly. Pass the base ref, package versions, rehearsal/fixture procedure and build commands to the next child. Record actual platforms and evidence.

## Idempotence and Recovery

Work forward from checkpoints. Seihou migrations can leave partial edits. Compare the source changes and recorded receipts before resuming a failed edge. Regeneration must converge on the same tree. For database retries inspect the pg-migrate ledger and restore a fresh disposable copy if the rehearsal failed. For a real cutover the operator quiesces writers, backs up first, verifies the schema before starting workers, and restores the matching binaries and backup together if rollback is required. Preserve original SQL, journals and checksums.

## Interfaces and Dependencies

This child can start immediately. It owns the versioned build and existing ops-hook compatibility consumed by [the UI integration](141-expose-shikigami-inspection-to-keiro-ui-with-the-ops-blueprint.md). Use released source plus the producer-maintained migration guidance. [Keiro edges](mori://shinzui/keiro/blueprints/keiro-upgrade) · [Kioku edges](mori://shinzui/kioku/blueprints/kioku-upgrade) · [Settei edge](mori://shinzui/settei/blueprints/settei-upgrade) · [Store edges](mori://shinzui/kiroku/blueprints/kiroku-upgrade) · [PGMQ adapter](mori://shinzui/shibuya-pgmq-adapter/blueprints/shibuya-pgmq-adapter-upgrade) · [Kiroku adapter](mori://shinzui/kiroku/blueprints/shibuya-kiroku-adapter-upgrade).
