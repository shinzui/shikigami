# Shikigami deployment readiness, 14 December 2026

**Hold shared deployment.** Continue the operator pilot. The first change should restore compatibility for authors of v1 flow packs. The next milestone should prove one authorized action through the installed Kikan distribution, including what happens when the worker stops mid-delivery.

This audit treats wide deployment as [MasterPlan 22 stage 3](../masterplans/22-rebuild-shikigami-as-a-kernel-where-use-cases-are-declared-not-coded.md), which includes use by anyone beyond the operator. It covers master at `4895f8f5` on arm64 macOS with GHC 9.12.4. The comparison starts at `api-baseline-v1` (`89151747`), 121 commits earlier. No live deployment, paid model call, Linux qualification or production restore was attempted.

The refactor preserved the tested kernel boundaries, declared workflow compatibility and stock HTTP lifecycle. The two failing repository checks are the public API baseline and Haskell conventions. The main rollout risk is whether the *same installed release* can identify the caller, execute within the agent's authority and recover its receipt after interruption.

## Release findings

1. **Existing packs fail to compile.** [FlowPack](../../shikigami-core/src/Shikigami/Flow/Pack.hs#L168) gained two required strict fields. The [export checker](../../tools/api-baseline/src/ApiBaseline/Check/ExportList.hs#L23) sees new names, so it understates the impact on constructors. GHC rejected the v1 example for missing `workspaceSites` and `directorySources`, and the example immediately before `08c06f88` for missing `directorySources` alone. The current example compiled. Preserve the old construction form with empty registrations by default, offer an explicit opt-in for each extension, and compile the old sources in CI. Follow the [stable compatibility policy](../architecture/api-baseline.md#the-three-stability-levels) before updating pins. Both CLI changes were a new `directory` command.
2. **The installed roles cannot yet reproduce the Kikan service.** [Cabal](../../packs/kikan-shikigami/kikan-shikigami.cabal#L35) defines a Kikan server, scheduler and consumers. The [frozen build roots](../../tools/qualification/export-cohort.py#L31) select only the Kikan worker and workspace supervisor. The [build](../../tools/qualification/verify-cohort.py#L22) disables unselected components. The stock server lacks the Meibo binding. [Process Compose](../../process-compose.yaml) supplies PostgreSQL and schema setup only. Update [plan 31](../plans/31-deployable-service-stack-process-compose-packaging-and-configuration.md) for the post-refactor roles. Start with the Kikan server and worker plus the migrator. Add the scheduler and consumers for scheduled and broker workloads.
3. **The API cannot distinguish multiple callers.** The [verifier](../../shikigami-server/src/Shikigami/Caller/Verifier.hs#L25) returns anonymous or one configured bearer identity. [Startup](../../shikigami-server/src/Shikigami/Server/Boot.hs#L138) only warns when authentication is disabled off loopback. [Run reads](../../shikigami-server/src/Shikigami/AgentRun/Handler.hs#L35) use the agent and run identifiers without caller-specific filtering. Require verified, scoped callers before opening access ([IR-31](../improvement-requests/verify-shomei-callers-on-the-agent-and-approval-api.md)). Test the separate outbound authorization decision with real services ([IR-29](../improvement-requests/run-kikan-checkaction-conformance-in-ci.md)). The Labs pilot in `mori://tan/tan-ng-labs/plans/27-deploy-meibo-as-the-labs-directory` demonstrated lifecycle admission through an operator command. Execution of a protected effect remains to be proved there.
4. **Recovery needs a deployment rehearsal.** The [server](../../shikigami-server/src/Shikigami/Server/Boot.hs#L188) gives Warp 30 seconds to drain. The [worker](../../shikigami-workers/src/Shikigami/Workers/Shutdown.hs#L31) unwinds its main thread. The HTTP fixture stops a worker after completion. That leaves outstanding work during termination untested by this smoke. Five application migrations (0054–0058) landed since v1. Rehearse an upgrade on populated data and restore the matching database, binaries and configuration together using the [rollout runbook](../operations/keiro-0.26-rollout.md).

## First deployment rehearsal

Keep the rehearsal operator-only and isolated. Use the [service health workload](../plans/79-qualify-local-agent-execution-and-prioritize-production-readiness.md) with one agent, one governed destination and a recorded build revision.

- Submit the same request twice. Require one run ID, one downstream effect and a durable receipt correlated to the caller, agent, authorization decision and target.
- Pause the principal, let a directory snapshot expire, revoke a grant before publish and interrupt the authorizer in separate trials. Require zero unauthorized effects and distinguish denial from unavailability. Confirm recovery after refresh.
- Send SIGTERM under load. Measure intake stop, settlement, telemetry flush and exit against the configured bound. Interrupt delivery after downstream acceptance and before receipt persistence. Verify one downstream effect after restart and preserved evidence.
- Restore a populated backup in isolation and resume a pending workflow. Verify the migration ledger, schema, idempotent second migration and retained state. Reconcile any accepted work before rollback. Hold promotion for duplicate effects, lost receipts, unauthorized reads, stale admissions or an unbounded shutdown.

**Promotion order.** Keep the first run on loopback with explicit authentication. After the rehearsal, exercise two different verified principals against the same agent and prove that a grant for one target cannot be used for another. Require clean compatibility checks, the stage 3 authority work below and a successful recovery rehearsal on the target platform before inviting a second operator. Start with one team and expand only the workloads covered by those results.

## Limits by workload

- **Organizational coding and tools.** The [binding](../../packs/kikan-shikigami-binding/src/Kikan/Shikigami/Binding/Authority.hs#L230) refuses launches despite the upstream action recorded in `mori://shinzui/kikan-en/okf/improvement-requests/concepts/IR-5`. The [worker](../../shikigami-workers/src/Shikigami/Workers/Command/Worker.hs#L274) separately refuses coding outside local-operator and [installs no declared tool runners](../../shikigami-workers/src/Shikigami/Workers/Config.hs#L282). Qualify exact action mapping, deadlines, output bounds and process confinement together under [ADR 126](../adr/0126-coding-agents-are-durable-workers-and-batch-qualification-is-tier-scoped.md). Preserve the refusal until then.
- **Enrolled machines.** The [gateway relay](../../packs/machine-pack/gateway/MachinePack/Relay.hs#L99) calls [startDirectory without registered sources](../../shikigami-core/src/Shikigami/Directory.hs#L361). It cannot follow the [operator guide](../operations/machines.md#L104) with a Meibo-backed worker. Provide the same live source and prove delayed receipt handling across pause and recovery before the two-Mac and partition trials in [MasterPlan 21](../masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md).
- **Typed model decisions and approvals.** Close the [unterminated stream case](../plans/74-run-shikumi-decisions-through-governed-provider-calls.md) before relying on streamed decisions. Require [authorized, idempotent resolution](../improvement-requests/serve-durable-approval-requests-and-resolution.md) for shared approval queues. Keep production practice review gated by [reservation](../plans/60-harden-practice-review-attention-reservation-and-specialist-failure-boundaries.md) and [resolver entitlement](../plans/61-enforce-practice-review-resolver-entitlement-and-harden-the-authorization-envelope.md).

## Checks on this revision

| Check | Result |
| --- | --- |
| `just api-baseline` | Failed. 18 of 21 clean. Changes in `flow-sdk`, `cli-shikigami` and `cli-shikigami-machine-admin`. Used the existing Cabal build tree. |
| `just haskell-conventions` | Failed with 119 findings, including 98 generated banner mismatches and a missing owner for the new directory command. All 13 checker tests passed when run separately. See [IR-28](../improvement-requests/make-the-haskell-conventions-gate-pass-at-head.md). |
| `just keiro-gate api-baseline-v1` | Passed. Regeneration unchanged, diff replay-neutral and 224 conformance assertions passed. This checks declared contracts. It does not exercise a production journal. |
| `just kernel-fitness` and `just capabilities-validate` | All 11 boundary checks passed. Catalog validated 40 capabilities and 136 evidence links. |
| Core test executable | 881 of 881 passed with two test threads and four RTS capabilities, also on a serial retry. Default concurrency during a build produced 17 provider fixture failures. One serial attempt was interrupted after stalling at CLI idle cleanup. That case passed three isolated repeats. See [FRIC-130](../friction-log/130-concurrent-cold-packaging-starves-timing-sensitive-core-fixtures.md). |
| `just migration-schema-isolation` and `shikigami-migrations-smoke` | Passed, including all 11 migration tests for fresh provisioning, repeat application, schema drift and ledger validation. |
| `just hurl` and `shikigami-server-test` | Passed 39 Hurl requests across eight files plus CLI checks and 97 server tests. The stock heartbeat fixture uses no external sink. |
| `kikan-shikigami-binding-test` and `kikan-shikigami-test` | All 91 binding tests and 45 distribution tests passed, including stale directory refusal, revocation before publish and recovery of a receipt after remote acceptance. These use fixtures. |

The four suites outside core ran with `cabal test kikan-shikigami-binding-test kikan-shikigami-test shikigami-server-test shikigami-migrations-smoke -j1 --test-show-details=direct --test-options='--num-threads=1'`. Together with core they passed 1,125 cases. The kernel check repeats a subset of core. This was a targeted audit, with no full worker or core PostgreSQL suite run.

### Reproduce the source compatibility check

From the audited revision, build `flow-pack-examples` and run the following in the development shell. Each probe uses the current SDK and example dependencies. The first two produce GHC-95909. The third succeeds.

```sh
cabal build flow-pack-examples
scratch=$(mktemp -d)
for rev in api-baseline-v1 08c06f88^ 4895f8f5
do
  git show "${rev}:packs/flow-pack-examples/src/FlowPack/Examples.hs" > "$scratch/Examples.hs"
  cabal exec -- ghc -fno-code -fforce-recomp -XGHC2024 -XDuplicateRecordFields \
    -XOverloadedStrings -XNoFieldSelectors -XOverloadedRecordDot -XOverloadedLabels \
    -package-id shikigami-core-0.1.0.0-inplace-flow-sdk \
    -package-id shikigami-core-0.1.0.0-inplace-pack-sdk \
    -package-id flow-pack-examples-0.1.0.0-inplace-bodies \
    -package-id flow-pack-examples-0.1.0.0-inplace "$scratch/Examples.hs"
done
```
