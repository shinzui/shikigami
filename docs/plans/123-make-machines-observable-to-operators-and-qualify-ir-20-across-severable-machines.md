---
id: 123
slug: make-machines-observable-to-operators-and-qualify-ir-20-across-severable-machines
title: "Make machines observable to operators and qualify IR-20 across severable machines"
kind: exec-plan
created_at: 2026-11-04T19:26:00Z
intention: "intention_01m6m0b6zxebfv3yatcy7fvbgk"
master_plan: "docs/masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md"
provenance:
  created_by:
    model: "claude-fable-5-1"
    harness: "claude-code"
    at: 2026-11-04T19:26:00Z
  reviews:
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-01T01:45:35Z
      verdict: "comments"
      note: "CAP-30 is stale (CAP-38); ADR distillation is scheduled too late for ADR 0129; no real-use gate before the three-guest matrix."
  revisions:
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-01T23:55:58Z
      mode: "update"
      note: "Reconcile with ADR 0135 pack verbs and metrics, real-use gate ordering, ADRs moved to deciding children"
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-03T13:39:13Z
      mode: "implement"
      note: "EP-4 M4: partition relocation, live fences, Linux packaging, ADR 0141; native relay cases moved to plan 123"
---

# Make machines observable to operators and qualify IR-20 across severable machines

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Plans 119 through 122 give Shikigami enrolled machines, a local policy each machine enforces, a daemon that hosts workspace operations, and a central relay that places assignments on machines and settles their receipts. After them an operator still cannot answer the ordinary questions without reading tables: which machines are enrolled, which are connected and for how long they have been away, what policy revision each runs, what is queued or unresolved on each, and whether a fence is still pending. And nothing yet shows, on separate machines behind a network that can be cut, that the nine acceptance cases of [IR-20](../improvement-requests/execute-governed-work-through-machine-daemons.md) hold together.

After this plan an operator of a distribution that composes the machine pack (the machine distribution's `shikigami-machine-admin`, or the Kikan distribution's `kikan-shikigami`) can run `shikigami-machine-admin machines list --json` to page every machine with its status, connection state, platform, containment profile and policy revision, and `shikigami-machine-admin machines inspect machine-a --json` to see its command counts by state, its unresolved commands (paged), its pending fences and its active workspaces; `--fail-when-disconnected 600` makes the inspection exit 2 when the machine has been away longer than ten minutes, so a cron job or a monitor can alert. On the machine itself, `shikigami-machine status --json` reports the daemon's view (key fingerprint, gateway pin, last connection state, loaded policy revision, containment and ledger counts) and `shikigami-machine check-policy --json` validates the machine's local-operator approvals file exactly as the daemon would load it. The worker of a composing distribution (`shikigami-machine-worker` or `kikan-shikigami-worker`) samples machine gauges, including the count of disconnected enrolled machines and the age of the oldest one, and the gateway counts sessions, receipts and refusals, all on the kernel's pack instruments with no machine name, identifier or path as an attribute. An operations guide, `docs/operations/machines.md`, explains the whole lifecycle.

The plan then closes the request. A harness, `tests/workspace/run-machines-apple.sh`, starts three disposable Apple containers on a dedicated `container network`: one central runtime and two machines, one using the contained backend (Linux systemd, process tools allowed) and one using the local-host backend (no process tools). It enrolls both, runs the nine IR-20 acceptance cases as named checks, severing a machine's network path from inside its guest and restoring it, and copies bounded evidence back. That evidence is retained under `docs/evidence/plan-123/`, IR-20's lifecycle is set to completed, and MasterPlan 21 is closed. This plan is EP-5 of [MasterPlan 21](../masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md). It starts only when EP-3 ([plan 121](121-host-workspace-operations-on-the-machine-with-local-deadlines-and-retained-receipts.md)) and EP-4 ([plan 122](122-place-assignments-on-machines-and-relay-durable-commands-with-absence-and-partition-fencing.md)) are Complete; EP-4 is not Complete until its milestone 3, the real-use gate (a real agent run by `shikigami-agent-run` edits and commits on a second real Mac through the daemon), and its milestone 4 have passed.


## Progress

- [x] Milestone 1 (2026-12-03): the `machines list|inspect` admin verbs and the daemon's `status` and `check-policy` commands exist, are bounded, leak no key, code, path or command body, and their help text extends EP-1's provisional `api-baseline` surfaces for `shikigami-machine-admin` and `shikigami-machine`.
  - `MachinePack.Store` gained `inspectMachineListTx` (keyset-paged by name, with `next`) and `inspectMachineWorkTx` (counts by state, unresolved commands paged by command ID, at most 100 pending fences and active workspaces). `MachinePack.Command.Inspect` holds the verbs.
  - The daemon gained `status` (`MachinePack.Daemon.Status`, with `summarizeLedger` in `MachinePack.Ledger`) and `check-policy` (`MachinePack.Daemon.CheckPolicy`). The running daemon publishes `status.json` on every session transition and policy load.
  - Help surfaces: `cli-shikigami-machine-admin` adds `machines relocate|list|inspect`, and `cli-shikigami-machine` adds `status` and `check-policy`. Both are re-pinned, and `just api-baseline` is clean.
  - Evidence:
    - `machine-pack-test` 147/147, with new cases in `CommandStoreSpec` (counts, the unresolved page boundary, fences, workspaces, corrupt-envelope refusal, list paging), `AdminSpec` (parsing, keys, no `publicKey`, `code`, `operation` or `receipt`, unknown name exits 1, both `disconnectedExitCode` branches), `LedgerSpec` (status keys, no key bytes, a corrupt record refused) and `PolicySpec` (summary without program or path, `reloadRequired`, no `machine` section refused).
    - `cabal test machine-distribution-test` 6/6.
    - Against a disposable migrated PostgreSQL with two offered machines, `shikigami-machine-admin machines list --json | jq '(.machines | length), .next'` printed `2` and `null`, and `kikan-shikigami machines list --json` printed the identical page. `machines inspect laptop-a --fail-when-disconnected 60` exited 2 for a machine that never connected.
- [x] Milestone 2 (2026-12-03): the pack's gauges and counters are recorded with closed attribute values only, `docs/operations/machines.md`, the configuration guide additions and a validated capability entry exist.
  - `MachinePack.Metrics` supplies the eight gauges as `machinePack.gauges`, and `countSession` and `countReceipt`. The gateway counts sessions opened, closed and refused; the relay counts each newly settled receipt and refusal.
  - `MetricsSpec` drives every refusal, close reason, operation class and fixture-free outcome through a recording `PackMetrics`: keys are among the five, values among the closed labels and under 32 characters. A `CommandStoreSpec` case reads every gauge empty, with two never-connected machines, with one disconnected, and with both connected and one command in each open state and one pending fence.
  - `docs/operations/machines.md` gains sections 7 (inspect), 8 (daemon checks), metrics and the new exit statuses. `docs/operations/configuration.md` gains "Machines pack settings" and the two binaries' rows. `docs/capabilities/enrolled-machine-daemons.md` is CAP-39; `just capabilities-validate` reports 39 capabilities and 125 evidence links.
  - `machine-pack-test` 150/150, `machine-distribution-test` 6/6, `just kernel-fitness`, `just keiro-gate` and `just api-baseline` clean.
- [ ] Milestone 3: `bash tests/workspace/run-machines-apple.sh --smoke` enrolls both machines across three guests on a dedicated network, runs one edit and commit on each backend, severs and restores one machine during a command, and tears everything down.
- [ ] Milestone 4: `bash tests/workspace/run-machines-apple.sh --qualify` passes all nine IR-20 cases; evidence is under `docs/evidence/plan-123/`; IR-20 is `completed`; MasterPlan 21 is closed after its ADR distillation pass.


## Surprises & Discoveries

- Observation (2026-12-01, while revising against `b3cb6342`): `just kernel-fitness` (`shikigami-core/test/Shikigami/KernelBoundarySpec.hs`) refuses a package under `packs/` whose name starts with `shikigami-` (`PrefixedOutOfCorePackage`), a pack that also has an executable (`PackShipsExecutable`), and a pack main library that depends on anything but `shikigami-core:flow-sdk` and `shikigami-core:pack-sdk` or on a package in `forbiddenInLightPackages` such as `warp` (`PackEscapesSdk`). The first contract draft (`packs/shikigami-machines` with its own executables) broke all three. The MasterPlan's final Integration Points adopted `packs/machine-pack` (SDK-only main library, sublibraries `protocol`, `gateway` and `daemon`) and the library-less `packs/machine-distribution` for the executables; this plan follows that layout.
  Evidence: the synthetic case in `KernelBoundarySpec.hs` expects `[PrefixedOutOfCorePackage "shikigami-ledger", PackShipsExecutable "shikigami-ledger", …, PackEscapesSdk "shikigami-ledger" "warp"]`.
- Observation: a `PackGauge` (`shikigami-core/src/Shikigami/Flow/Pack.hs`) is one `Int64` recorded on `shikigami.pack.gauges` with only the `pack` and `gauge` attributes, sampled every fifteen seconds by the worker's `Shikigami.Telemetry.Sampler`. It cannot carry a machine attribute, and a process that is not a worker (the gateway) samples none. The final contract therefore exports the count of disconnected enrolled machines and the age of the oldest one, and per-machine age is read through `machines list --json`.
- Observation: no `api-baseline` surface pinned a pack's admin verbs. The stable `cli-shikigami` surface checks the stock `shikigami` executable, which composes no pack, and the existing pack verbs (`watchdog`, `proposals`) are on no surface. The final contract has EP-1 add provisional `CliHelp` entries for `shikigami-machine-admin` and `shikigami-machine`; this plan extends them with its verbs.
- Observation: the Linux runtime closure (`nix/qualification-package.nix`, exposed as `packages.<system>.shikigami-runtime` in `flake.module.nix`) builds only the seven stock packages (`packages: packages/*/*.cabal`, `assert builtins.length applicationPackages == 7`), and [ADR 0129](../adr/0129-the-kernel-owns-primitives-and-use-cases-ship-as-declarations-or-packs.md) records that packaging a distribution with Nix is a follow-up. A guest cannot run the machine distribution's executables until a plan packages them. The final contract gives the `aarch64-linux` daemon attribute to EP-3's contained-backend milestone, and this plan relies on EP-4 milestone 4 for the gateway and `shikigami-machine-worker` (see Interfaces and Dependencies).
- Observation: `packs/examples-distribution` has an admin and an agent-run executable but no worker. The final contract therefore adds `shikigami-machine-worker` to `packs/machine-distribution`, and the matrix's central guest runs that distribution rather than the Kikan one.


## Decision Log

- Decision: IR-20 qualification requires at least two enrolled machines behind a network the harness can sever; host suites, the PostgreSQL fake-daemon cases and single-guest runs are supporting evidence and do not qualify the request.
  Rationale: The request's acceptance preamble says so, and the partition cases (4, 5 and 6) have no meaning on one host.
  Date: 2026-11-04

- Decision: Severance is a guest-side firewall rule (an `iptables` DROP in both directions between the machine and the gateway's address and port) applied and removed inside the machine guest, not detaching the container from its network.
  Rationale: Apple `container` 1.5.0 (rechecked on 2026-12-01) offers `container network create|delete|list|inspect|prune` and `container run --network`, but no verb to detach a running container from a network or reattach it. Detaching would mean stopping the guest and would conflate a partition with a daemon restart (case 6). A firewall rule cuts only the path, keeps the daemon running and is reversible without changing the guest's address.
  Date: 2026-11-04

- Decision: IR-20 is marked completed only by this plan, after the nine-case matrix passes on the multi-machine harness; no earlier child changes the request's status.
  Rationale: Earlier children prove parts of the request with fixtures, single guests and the real-use gate. Claiming completion before the integrated evidence exists would overstate it.
  Date: 2026-11-04

- Decision: Reconcile with the MasterPlan's 2026-12-01 contract. Operator inspection is the machines pack's admin verbs (`machines list|inspect`) run by a distribution's admin command, reading `MachinePack.Store`; there is no `shikigami-server` command module. Metrics are the pack's `PackGauge`s and `PackMetrics` counters on the kernel's `shikigami.pack.gauges` and `shikigami.pack.events` instruments; no `ShikigamiMetrics` field is added, and no attribute carries a machine name, any identifier or a path (this reverses the 2026-11-04 decision that allowed `machine.name`). The daemon gains `status` and `check-policy`; the local policy it checks is the machine's local-operator approvals file with its `machine` section ([ADR 0136](../adr/0136-a-machine-local-policy-is-the-local-operator-approvals-file.md)). The matrix runs after the real-use gate and includes a local-host-backend machine. This plan writes none of the initiative ADRs; EP-1, EP-2 and EP-4 write them while implementing, and this plan only cites them and performs the MasterPlan-completion distillation pass. The highest capability handle is `CAP-38`, not `CAP-30`.
  Rationale: The user's three decisions of 2026-12-01 ([ADR 0135](../adr/0135-machine-daemons-ship-as-a-pack-behind-a-kernel-workspace-site-port.md), ADR 0136, and the real-use gate) and the 2026-11-30 review's finding 10 (ADRs scheduled too late for [ADR 0129](../adr/0129-the-kernel-owns-primitives-and-use-cases-ship-as-declarations-or-packs.md)). Pack instruments already exist for exactly this purpose, and a machine label is unbounded across organizations.
  Date: 2026-12-01

- Decision: Extend EP-1's provisional `CliHelp` surfaces for `shikigami-machine-admin` (adding `["machines", "list"]` and `["machines", "inspect"]`) and `shikigami-machine` (adding `["status"]` and `["check-policy"]`) rather than registering surfaces of this plan's own.
  Rationale: The final contract assigns those entries to EP-1, which ships the first verbs of each executable. Operators will script `machines inspect --fail-when-disconnected`, so a renamed option should fail a check; the stable `cli-shikigami` surface cannot see pack verbs.
  Date: 2026-12-01

- Decision: The matrix's central guest runs the machine distribution (`shikigami-machine-gateway`, `shikigami-machine-worker`, `shikigami-machine-admin`), not the Kikan distribution. The Kikan distribution's machine verbs are covered by EP-1's and EP-4's suites.
  Rationale: The machine distribution composes only `machinePack`, needs no Kikan service settings, and is the composition EP-4 milestone 4 already qualifies in Linux guests, so the matrix reuses its Linux build.
  Date: 2026-12-01


- Decision: Milestone 1 departs from the sketched interfaces in these ways.
  - `--fail-when-disconnected` parses a `NominalDiffTime`, not `Duration "machine-disconnected"`. The pack's main library sees only the SDKs, which do not export `Shikigami.Duration`.
  - `inspectMachineWorkTx` returns `CommandStoreError`, the error type of the command tables it reads. `machines inspect` prints `{"machine": <registry view>, "work": <MachineWork>}`. Workspaces and fences name the workspace as `provider/resource`, the key the relay tables use.
  - `DaemonStatus.containment` is a `Maybe`, because a daemon that has not run since enrollment has written no status record.
  - `status.json` holds only the connection and the containment. The loaded revision is the `policy-revision` file that `reload` already waits on.
  - `summarizeLedger` counts a command directory with neither record yet as in progress, and skips a record the running daemon removes during the read. Recovery's own rule, refusing such a directory, is unchanged.
  - `check-policy` does not need `machines.daemon`. Without it, `--approvals` or the default path is checked and there is no running revision.
  - The verbs' JSON is built by `machinesListDocument` and `machinesInspectDocument`, which the tests call. Capturing standard output races with other cases that tasty runs concurrently.

  Rationale: Each keeps a boundary another plan fixed (the SDK-only main library, the relay's error types and keys), or keeps a read safe beside a running daemon.
  Date: 2026-12-03

- Decision: The central guest runs the Kikan distribution's `kikan-shikigami-worker` beside the machine distribution's gateway and admin command. This supersedes the 2026-12-01 decision that it runs only the machine distribution.
  - `machine-distribution` gained no worker. Plan 122 packages `kikan-shikigami-worker` with the other two as `packages.aarch64-linux.shikigami-machine-central`, which built in an Apple container on 2026-12-03, and `x86_64-linux` built on the configured remote builder.
  - The guest therefore also needs the Kikan service settings.

  Rationale: Plan 122's Decision Log (2026-12-03, packaging).
  Date: 2026-12-03

- Decision: Milestone 2 departs from the sketch in four places.
  - The constructors are `OpenedSession`, `ClosedSession` and `RefusedSession`; `SessionClosed` already names a protocol frame.
  - A gauge's sample returns `Right (Just level)`. `runTransactionNoRetry` yields the transaction's value and reports a store failure through the effect, which the worker's sampler already turns into `Left "store unavailable"` and its `pack_gauge_sample_failed` event.
  - The relay counts a receipt only when it newly settles a command, after reading the command's operation class with `commandClassTx` in the same transaction. A repeated receipt counts nothing, so the counter is one per command.
  - `GatewayExtension` and `newRelay` take the `PackMetrics` built in `runGateway` from `withRunTelemetry`'s instruments. Tests pass `noPackMetrics`.

  Rationale: Keeps one count per settled command, reuses the sampler's failure path, and avoids a second instrument.
  Date: 2026-12-03

## Outcomes & Retrospective

(To be filled during and after implementation.)


## Context and Orientation

Shikigami is a Cabal multi-package Haskell service. The seven stock packages are `shikigami-core` (domain behavior and PostgreSQL stores), `shikigami-workers` (long-running loops and the supervised workspace adapters), `shikigami-server` (the HTTP API and the stock `shikigami` admin command), `shikigami-migrations` (append-only SQL, whose manifest `shikigami-migrations/sql-migrations/manifest` currently ends at `0055-repository-evidence-reads.sql`), `shikigami-agent`, `shikigami-client` and `shikigami-agent-launch`. Since [ADR 0129](../adr/0129-the-kernel-owns-primitives-and-use-cases-ship-as-declarations-or-packs.md) the kernel's namespaces are a closed list in the `kernel` section of `tools/style/module-ownership.json`, and use cases ship as *packs* under `packs/`: a pack is a Cabal package with a library that reaches the kernel only through `shikigami-core:flow-sdk` and `shikigami-core:pack-sdk`, and contributes a `FlowPack` value (`shikigami-core/src/Shikigami/Flow/Pack.hs`). A *distribution* is a package under `packs/` with executables and no library that composes packs into the stock roles ([ADR 0131](../adr/0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md)): `packs/kikan-shikigami` builds `kikan-shikigami-worker`, the `kikan-shikigami` admin command and others from the list in `packs/kikan-shikigami/src-shared/Packs.hs`. `just kernel-fitness` enforces these rules: no `shikigami-` prefix under `packs/`, no executable in a pack, and an SDK-only pack main library.

By the decision of [ADR 0135](../adr/0135-machine-daemons-ship-as-a-pack-behind-a-kernel-workspace-site-port.md), everything that knows what a machine is lives in the *machine pack*, the Cabal package `machine-pack` at `packs/machine-pack`, module root `MachinePack`, exporting `machinePack :: FlowPack`. Its main library depends only on the two SDK components and its own `protocol` sublibrary, and holds the admin verbs, pack settings, gauges, registry and command stores and the site registration. The sublibrary `machine-pack:protocol` holds `MachinePack.Types`, `MachinePack.Protocol` and `MachinePack.Bounds` under the same SDK-only rule. The sublibrary `machine-pack:gateway` (`MachinePack.Gateway`, `MachinePack.Relay`) may depend on `shikigami-core`, `shikigami-migrations`, `shikigami-workers`, `warp`, `warp-tls` and `wai-websockets`. The sublibrary `machine-pack:daemon` (`MachinePack.Client`, `MachinePack.Identity`, `MachinePack.Policy`, `MachinePack.Ledger`, `MachinePack.Host`) may depend on `shikigami-core`, `shikigami-core:local-host` and, from EP-3's contained backend on, the worker package's physical modules. The main library never depends on `gateway` or `daemon`; they may depend on it. The executables live in the library-less package `packs/machine-distribution`: `shikigami-machine-gateway`, `shikigami-machine`, `shikigami-machine-admin` (the admin command composed with `[machinePack]`), `shikigami-machine-agent-run` and `shikigami-machine-worker`. `packs/kikan-shikigami/src-shared/Packs.hs` also lists `machinePack`, so the machine verbs appear in both `shikigami-machine-admin` and `kikan-shikigami`. The vocabulary, in `MachinePack.Types` from [plan 119](119-enroll-machines-and-hold-outbound-daemon-sessions-with-revocable-identities.md), includes `MachineId`, `MachineName` (1 to 64 lowercase letters, digits and hyphens), `KeyFingerprint`, `MachineStatus` (`Offered | AwaitingApproval | Enrolled | Revoked`), `Platform`, `ContainmentProfile` (`SystemdCgroupV2 … | NoProcessProfile`), `ConnectionState` (`NeverConnected | Connected {since, session} | Disconnected {since, lastSession}`), `OperationClass` (`ProvisionClass | ReadClass | EditClass | ProcessClass | GitClass | IntegrationClass | OwnershipClass | CleanupClass`), `PolicyRevision` and the closed `MachineRefusal` (`OutsidePolicy !OperationClass | WrongMachine | StaleEpoch | UnknownRepository | PrincipalNotApproved | UnqualifiedContainment | CeilingExceeded !CeilingKind | DeadlinePassed | MalformedCommand | MachineRevoked`). `MachinePack.Protocol` holds the frames and `MachineOutcome`, whose refusal constructor is `RefusedByMachine`. `MachinePack.Store` (plan 119) owns the registry tables `shikigami.machines`, `shikigami.machine_enrollments` and `shikigami.machine_sessions` and exposes, among others, `inspectMachineTx` and `inspectMachinePageTx`. Plan 122 adds `shikigami.machine_commands` (with the closed command states `Queued | Delivered | Settled | Refused | Unresolved | Superseded`, called `CommandState` here; use the name plan 122 gave it) and `shikigami.machine_fences`, and the functions `enqueueCommandTx`, `deliverableCommandsTx`, `settleCommandTx`, `supersedeCommandsTx`, `recordPendingFenceTx` and `markFenceAppliedTx`.

The *gateway* is the executable `shikigami-machine-gateway`, the central process that accepts each daemon's outbound WebSocket-over-TLS session. The *daemon* is the executable `shikigami-machine` that runs on a machine; it holds no database credential and refuses to start if one is configured. Its identity (private key, machine id and gateway pin) is kept by plan 119's `MachinePack.Identity`. Its *ledger* (`MachinePack.Ledger`, [plan 120](120-enforce-local-machine-policy-over-typed-bound-commands-with-a-retained-ledger.md)) keeps, beside it, the greatest applied fence and the provisioned commit per workspace, and per command the admitted envelope, receipt and acknowledgement marker, as fsynced files under the daemon's state directory, and `recoverLedger` refuses to start on a corrupt record. The machine's *local policy* is its local-operator approvals file (`schema/LocalOperator.dhall`, loaded by `loadLocalApprovals` in `shikigami-core/src/Shikigami/Trust/LocalOperator/Approvals.hs`) with the optional `machine` section that EP-2 adds; `MachinePack.Policy` builds `MachinePolicy` from it and computes `policyRevision`. A *backend* is how the daemon physically executes ([plan 121](121-host-workspace-operations-on-the-machine-with-local-deadlines-and-retained-receipts.md)): the *local-host backend*, built on `shikigami-core:local-host` ([ADR 0125](../adr/0125-host-process-adapters-live-in-a-public-local-host-sublibrary.md)), runs on every platform and refuses process operations; the *contained backend* runs only on Linux with a qualified systemd profile and adds process tools. A *pending fence* is a `shikigami.machine_fences` row recorded when an assignment is transferred away from a disconnected machine; the daemon applies it before any other exchange on its next session.

Operator verbs follow [ADR 0021](../adr/0021-operator-verbs-wrap-the-owning-library.md): a verb wraps the owning library's readers and writes no SQL. A pack contributes verbs as `AdminVerb {name, parser}` values (`shikigami-core/src/Shikigami/Pack/Admin.hs`); a distribution's admin command mounts them beside the kernel's verbs and hands each an `AdminContext` whose `runStore` verifies the schema and opens the store. The model to copy is `packs/flow-pack-watchdog/src/FlowPack/Watchdog/Command.hs`: one top-level verb with subcommands, a checked `--limit` (1 to 100), a `--fail-when-overdue` switch that exits 2, and a `reading` helper that runs one `REPEATABLE READ, READ ONLY` transaction through `runTransactionNoRetry`. Plan 119 created the pack's `machines` verb with `offer`, `approve` and `revoke`; this plan adds `list` and `inspect` to it. Bounded inspection follows [ADR 0071](../adr/0071-first-release-inspection-is-an-isolated-administrative-runtime.md): lifecycle metadata only, never protected bodies, and every page has a limit. Typed readers refuse a corrupt row inside the transaction ([ADR 0101](../adr/0101-process-intent-decoding-preserves-launch-and-receipt-uncertainty.md)).

Pack telemetry has two kernel-owned instruments (`shikigami-core/src/Shikigami/Telemetry/Metrics.hs`). A pack's `gauges :: [PackGauge]` field lists `PackGauge {name, sample}` values, where `sample :: PackSettings -> Eff AppEffects (Either Text (Maybe Int64))`; the worker's sampler (`shikigami-workers/src/Shikigami/Telemetry/Sampler.hs`) reads each every fifteen seconds and records it on `shikigami.pack.gauges` with attributes `pack` and `gauge`. The model is `sweepAgeGauge` in `packs/flow-pack-watchdog/src/FlowPack/Watchdog/Runtime.hs`. A counter is a call to `PackMetrics.count :: Text -> [(Text, Text)] -> IO ()`, which the kernel records on `shikigami.pack.events` with `pack` and `event` plus the bounded attributes given; `packs/flow-pack-initiative/src/FlowPack/Initiative/Runtime.hs` counts `refusal` with a `refusal.kind` attribute, the naming this plan follows. A long-running executable builds its instruments with `withRunTelemetry` (`shikigami-workers/src/Shikigami/Telemetry.hs`), which installs no-op providers unless `OTEL_EXPORTER_OTLP_ENDPOINT` is set. Health probes are governed by [ADR 0020](../adr/0020-readiness-covers-only-what-restarting-can-fix.md): readiness covers only what a restart can fix, so a disconnected machine never appears in a probe, and this plan changes neither probe.

Public surfaces are inventoried in `api-baseline/surfaces.dhall` under the policy of [ADR 0133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md) and `docs/architecture/api-baseline.md`. A `CliHelp {executable, verbs, goldens}` check compares each listed verb's `--help` with a golden file in `api-baseline/goldens/cli/`; `just api-baseline` checks every surface and `just api-baseline-pin <name>` re-pins one. Durable workflow bodies are checked by `just keiro-gate`; this plan changes none (see [workflow versioning](../workflow-versioning.md)).

Documentation lives in three governed places. `docs/operations/*.md` are plain Markdown runbooks; `watchdog.md` is the model for a pack's guide and `configuration.md` has "The settings" (with a "Kikan service settings" subsection as the model for pack keys) and "Which binary needs what". `docs/capabilities/` is an OKF bundle governed by `docs/capabilities/profile.dhall`; each entry carries `capabilityId`, `title`, `provider`, `status`, `stability`, `packages`, `requires`, `interface` and `evidence`. The highest handle today is `CAP-38` (`run-action-record.md`); the next is allocated with `okf id next docs/capabilities CAP --profile docs/capabilities/profile.dhall`. Relevant entries this one requires are `CAP-30` (repository catalog admission), `CAP-33` (local operator runs and repository grants) and `CAP-37` (flow pack composition). `just capabilities-validate` enforces the profile and the bundle's `log.md`, and `just capabilities-index` regenerates `index.md`. `docs/improvement-requests/` is another OKF bundle: a completed request carries `status: completed`, `completedAt` and `resolution` in its frontmatter and a replaced `## Status` paragraph (see `support-continuing-worker-sessions.md`); IR-20 already has `targetPlan: mori://shinzui/shikigami/masterplans/21-execute-governed-work-through-enrolled-machine-daemons`, which stays. `docs/improvement-requests/log.md` gets a dated `* **Completion**:` line, and `just improvement-requests-validate` and `just improvement-requests-index` check and regenerate the bundle. Earlier plans keep evidence under `docs/evidence/plan-<n>/`: `docs/evidence/plan-96/joint-native-qualification.json` is the model for retained JSON and `docs/evidence/plan-84/acceptance.md` for the acceptance matrix.

The Linux qualification environment is Apple containers, as `AGENTS.md` directs. `tests/workspace/run-apple.sh` is the one-guest recipe: it obtains a runtime store path (by default building `packages.x86_64-linux.shikigami-workspace-prototype` on the configured remote builder, FRIC-21), starts a disposable `docker.io/kindest/node` guest pinned by digest with `--arch arm64 --rosetta --cap-add ALL` and `/sbin/init`, installs D-Bus, PostgreSQL, Git, `jq` and an SSH server, generates a throwaway SSH key, verifies the guest host key, publishes SSH on loopback only, copies the closure with `nix copy`, copies only explicit fixture sources, runs `tests/workspace/run-linux.sh` in the guest (which provisions PostgreSQL 18 and configures the composed authority with `tests/workspace/fixture-oauth.py` as its fixture server), and on exit copies an allowlist of evidence files to a private task directory and stops the guest. `tests/workspace/build-apple.sh` builds a `packages.aarch64-linux.<attribute>` the same way. Apple `container` 1.5.0 has `container network create [--internal] [--subnet <subnet>] <name>`, `delete`, `list`, `inspect` and `prune`, and `container run --network <name>`; it has no connect or disconnect verb. It also steps each guest's realtime clock every thirty seconds (FRIC-24), which correctly expires the production absolute-deadline guard; the existing fixture observes a clock step before admitting short commands. Translated amd64 payloads fail inside the private workspace profile (FRIC-22), so payloads run native arm64.

The decisions this plan's matrix proves are [ADR 0060](../adr/0060-safe-recovery-spends-new-attempts-and-retains-independent-receipts.md) (a late receipt from a former attempt settles only that attempt's accounting), [ADR 0063](../adr/0063-handoffs-establish-epochs-only-after-fences-and-versioned-owner-receipts.md) (no successor writes the same resource before the former writer is fenced; a partition transfer satisfies it with a new workspace on an explicit base), [ADR 0036](../adr/0036-external-agent-actions-require-fresh-exact-authorization.md) (fresh exact authorization by the composed authority of [ADR 0123](../adr/0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md) and [ADR 0124](../adr/0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md) precedes every bound command), ADR 0135 and ADR 0136. The initiative ADRs are written by the children that make the decisions, during implementation, and receive numbers then: EP-1 writes *the thin daemon with no central credential* and *machine identity and session binding*; EP-2 writes *the intersection rule and command binding* (extending ADR 0136); EP-4 writes *absence as a queued state, where a timeout is never a failure* and *partition transfer to a new workspace on an explicit base*. This plan cites them by those names and writes none of them. New values follow [ADR 0080](../adr/0080-opaque-checked-values-do-not-expose-generic-construction.md) and [ADR 0081](../adr/0081-validated-results-use-private-seals-and-public-read-views.md), and records follow [the record patterns](mori://shinzui/haskell-jitsurei/docs/core-record-patterns): unprefixed strict fields under `DuplicateRecordFields`. The cross-repository standards are [the domain scalar standard](mori://shinzui/keiro-runtime-patterns/docs/architecture-domain-newtypes-and-typeids), [the vertical-slice guide](mori://shinzui/keiro-runtime-patterns/docs/architecture-vertical-slice-modules) and [the test layout](mori://shinzui/keiro-runtime-patterns/docs/architecture-test-layout).


## Plan of Work


### Milestone 1: Inspection verbs and daemon commands

The goal is that an operator can see every machine and its outstanding work centrally, and the machine's operator can see the daemon's state and check the approvals file locally, without any of these reads changing state or revealing secrets.

Add one bounded reader to `MachinePack.Store` beside plan 119's `inspectMachineTx` and `inspectMachinePageTx`. It reads plan 122's tables for one machine and returns counts, never envelopes or receipts:

```haskell
-- New in MachinePack.Store (EP-5).
newtype InspectionLimit = InspectionLimit Int      -- private; 1..100; parseInspectionLimit

data CommandCounts = CommandCounts
  { queued :: !Natural
  , delivered :: !Natural
  , settled :: !Natural
  , refused :: !Natural
  , unresolved :: !Natural
  , superseded :: !Natural
  }

data UnresolvedCommand = UnresolvedCommand
  { commandId :: !MachineCommandId
  , operationClass :: !OperationClass
  , state :: !CommandState                          -- Delivered or Unresolved
  , issuedAt :: !UTCTime
  }

data PendingFence = PendingFence
  { workspace :: !WorkspaceRef
  , fencedBelow :: !(StateRevision "worker-owner")
  , recordedAt :: !UTCTime
  }

data ActiveWorkspace = ActiveWorkspace
  { workspace :: !WorkspaceRef
  , assignment :: !AssignmentKey
  , epoch :: !(StateRevision "worker-owner")
  }

data MachineWork = MachineWork
  { commands :: !CommandCounts
  , unresolved :: ![UnresolvedCommand]              -- oldest first, at most the limit
  , unresolvedNext :: !(Maybe MachineCommandId)
  , pendingFences :: ![PendingFence]                -- at most 100
  , workspaces :: ![ActiveWorkspace]                -- from unsettled commands, at most 100
  }

inspectMachineWorkTx ::
  MachineId -> Maybe MachineCommandId -> InspectionLimit -> Transaction (Either MachineStoreError MachineWork)
```

`MachineStoreError` stands for whatever error type plan 119's store uses. The unresolved list is keyset-paged on the command id (UUIDv7, so ordered by time) and includes both `Delivered` and `Unresolved` commands, because both are outcomes the central side has not settled. Active workspaces are projected from the bindings of the machine's unsettled commands through the store's existing typed decoder; a corrupt envelope refuses the whole read. The view records have explicit `ToJSON` instances whose keys are the field names and no `FromJSON`, because nothing decodes an inspection view. If plan 119's page view does not already carry `ConnectionState`, extend `inspectMachinePageTx` additively so it does.

Add `list` and `inspect` to the pack's `machines` admin verb, in a new module `MachinePack.Command.Inspect` that plan 119's verb module imports:

```haskell
-- New in MachinePack.Command.Inspect (EP-5).
runMachinesList :: Maybe MachineName -> InspectionLimit -> AdminContext -> IO ()
runMachinesInspect ::
  MachineName -> Maybe MachineCommandId -> InspectionLimit -> Maybe (Duration "machine-disconnected") -> AdminContext -> IO ()
disconnectedExitCode :: Maybe (Duration "machine-disconnected") -> UTCTime -> ConnectionState -> ExitCode
```

`machines list [--after NAME] [--limit N] --json` prints one JSON object `{"machines": [...], "next": NAME|null}`; each machine has `name`, `status`, `fingerprint`, `platform`, `containment`, `policyRevision`, `connection` (with `state` and `since`), `enrolledAt` and `revokedAt`. The default limit is 20 and the maximum 100, as for the watchdog. `machines inspect NAME [--unresolved-after COMMAND] [--limit N] [--fail-when-disconnected SECONDS] --json` prints the registry view plus `MachineWork`; an unknown name exits 1 with `machine not found` on stderr. `--fail-when-disconnected` parses a nonnegative number of seconds into `Duration "machine-disconnected"` with `parseDuration` from `Shikigami.Duration`; after printing, the verb exits 2 when the state is `NeverConnected` or `Disconnected {since}` with now minus `since` above the duration, and 0 otherwise. `disconnectedExitCode` is pure so the pack test can check both branches without a database. As in the watchdog, both verbs accept `--json` and always print JSON; a text table is not part of this plan. Neither verb prints an enrollment code, a public key's bytes, a policy body, a command operation payload or a receipt.

On the daemon, add `status` and `check-policy` to `shikigami-machine`'s command parser (plan 119's daemon entry in the `daemon` sublibrary); the new modules below live in that sublibrary. Neither connects to the gateway or changes the ledger.

```haskell
-- New in MachinePack.Daemon.Status (EP-5).
data DaemonStatus = DaemonStatus
  { fingerprint :: !KeyFingerprint
  , gatewayPin :: !GatewayPin                       -- the pin type of plan 119's MachinePack.Identity
  , connection :: !ConnectionState                  -- last state the running daemon published
  , policyRevision :: !(Maybe PolicyRevision)       -- what the running daemon loaded
  , containment :: !ContainmentProfile
  , ledger :: !LedgerSummary
  }

data LedgerSummary = LedgerSummary
  { inProgress :: !Natural                          -- admitted, no receipt yet
  , unacknowledged :: !Natural                      -- receipt retained, no Ack
  , acknowledged :: !Natural
  , fencedWorkspaces :: !Natural
  }

readDaemonStatus :: FilePath -> IO (Either StatusError DaemonStatus)

-- New in MachinePack.Ledger (EP-5 adds; EP-2 owns the module).
summarizeLedger :: FilePath -> IO (Either LedgerError LedgerSummary)

-- New in MachinePack.Daemon.CheckPolicy (EP-5).
data PolicySummary = PolicySummary
  { policyRevision :: !PolicyRevision
  , repositories :: ![RepositoryId]
  , principals :: !Natural
  , containment :: !ContainmentProfile
  , ceilings :: !Ceilings                           -- EP-2's ceiling record
  , runningRevision :: !(Maybe PolicyRevision)
  }

checkPolicy :: FilePath -> FilePath -> IO (Either Text PolicySummary)   -- approvals path, state directory
```

`summarizeLedger` opens the ledger's files read-only, refuses a corrupt record with the same error `recoverLedger` uses, and never renames, repairs or deletes anything, so it is safe beside a running daemon. The running daemon's last connection state and loaded revision come from a small status record, `status.json` in the state directory, which this plan has the daemon's session loop rewrite by temporary file and atomic rename on every connection transition and policy load; the record is advisory, and a missing one reads as `NeverConnected` with no revision. `status --json` encodes `DaemonStatus` with exactly the keys `fingerprint`, `gatewayPin`, `connection`, `policyRevision`, `containment` and `ledger`. `check-policy [--approvals PATH] --json` loads the approvals file with the daemon's own loading path (`loadLocalApprovals`, then `MachinePack.Policy`), so it refuses exactly what the daemon would, including a file with no `machine` section; on success it prints `{"valid": true, ...summary}` and exits 0, on failure `{"valid": false, "error": <rendered ApprovalsError or policy refusal>}` and exits 1. When `runningRevision` differs from the file's revision it adds `"reloadRequired": true`, because the daemon reloads only on `shikigami-machine reload` or restart (ADR 0136).

Pin the new help text. EP-1 registered two provisional `CliHelp` entries in `api-baseline/surfaces.dhall`, one with `executable = "shikigami-machine-admin"` and one with `executable = "shikigami-machine"`. Extend the first entry's `verbs` with `["machines", "list"]` and `["machines", "inspect"]` and the second's with `["status"]` and `["check-policy"]`, then generate their goldens with `just api-baseline-pin <entry name>` for each entry, using the names EP-1 gave them. Leave the stability, enforcement and owner as EP-1 set them. The stable `cli-shikigami` surface must stay clean, which proves the stock admin command gained nothing.

Tests live in the machine pack's test suite (called `machine-pack-test` below; use the name EP-1 gave it). The inspection cases belong with the main library; the status and check-policy cases exercise the `daemon` sublibrary. A PostgreSQL case seeds two machines, sessions, commands in every state and a pending fence through plans 119's and 122's store functions, then runs `inspectMachinePageTx` and `inspectMachineWorkTx` and checks paging, the counts, the unresolved page boundary and the refusal of a corrupted envelope row. A command case runs the two verbs' run functions with an `AdminContext` whose `runStore` targets the migrated test database (`shikigami-server/test/Shikigami/Server/CommandSpec.hs` builds one; `packs/flow-pack-watchdog/test/FlowPack/Watchdog/CommandSpec.hs` is the model for testing a verb's run function) and checks the JSON keys, the absence of the strings `publicKey`, `code`, `operation` and `receipt`, the unknown-name exit and both `disconnectedExitCode` branches. A daemon case writes a fixture state directory, runs `readDaemonStatus` and `checkPolicy`, asserts the exact keys, that `BEGIN PRIVATE KEY` and the key file's base64 appear nowhere in the output, that a corrupt ledger record is refused, and that `check-policy` refuses an approvals file without `machine`.

The milestone is accepted when those suites pass, the checks under Concrete Steps pass, and against a developer database with two seeded machines `shikigami-machine-admin machines list --json | jq '.machines | length, .next'` prints `2` and `null`, and `kikan-shikigami machines list --json` prints the same page.


### Milestone 2: Metrics and documentation

The goal is that a monitoring system sees machine health without any identifier leaving the bounded label set, and that an operator has one guide for the whole lifecycle.

Add `MachinePack.Metrics` to the pack's main library and list its gauges in `machinePack`'s `gauges` field. The gauges export the count of disconnected enrolled machines and the age of the oldest one; a per-machine age is read through `machines list`, never exported:

```haskell
-- New in MachinePack.Metrics (EP-5).
machineGauges :: [PackGauge]
-- sessions.open                          open session rows
-- machines.enrolled                      Enrolled machines
-- machines.disconnected                  Enrolled machines with no open session
-- machines.disconnected.oldest_seconds   age of the oldest such disconnection; 0 when none
-- commands.queued, commands.delivered, commands.unresolved
-- fences.pending                         machine_fences rows not yet applied

data SessionTransition = SessionOpened | SessionClosed !CloseReason | SessionRefused

countSession :: PackMetrics -> SessionTransition -> IO ()
countReceipt :: PackMetrics -> OperationClass -> MachineOutcome -> IO ()

operationClassLabel :: OperationClass -> Text
refusalKindLabel :: MachineRefusal -> Text      -- CeilingExceeded _ renders "ceiling-exceeded"
outcomeKindLabel :: MachineOutcome -> Text
```

Each gauge is one aggregate query through `runTransactionNoRetry`, so a worker composed with the pack runs eight indexed count queries every fifteen seconds; no gauge pages or decodes envelopes. `countSession` records event `session` with attribute `transition` (`opened`, `closed`, `refused`) and, when closed, `reason` from plan 119's closed close-reason sum. `countReceipt` records event `receipt` with `operation.class` and `outcome`, and for `RefusedByMachine r` also event `refusal` with `operation.class` and `refusal.kind`. All label functions are total over closed sums and drop every payload, so no machine name, identifier, path or error text can reach an attribute. The `gateway` sublibrary (which may depend on the main library and on `shikigami-workers`) calls them where plan 119 opens, closes and refuses sessions and where plan 122 records a receipt. That requires the gateway's entry point in `MachinePack.Gateway` to take a `PackMetrics`, which this plan adds as an argument; the entry builds it as `PackMetrics (recordPackEvent metrics <the pack's name>)` inside `withRunTelemetry`, as `shikigami-workers/src/Shikigami/Workers/Command/Worker.hs` does for the worker, so `packs/machine-distribution`'s gateway `Main` stays a one-line call. The gauges are sampled by whichever worker composes the pack: `shikigami-machine-worker` or `kikan-shikigami-worker`. The daemon exports no metrics; its state is `status --json`. Neither health probe changes.

A pack test feeds a recording `PackMetrics` (as `packs/flow-pack-initiative/test-support/FlowPack/Initiative/Fixture/Proposing.hs` does) through every `MachineRefusal` and `MachineOutcome` constructor and asserts that every attribute key is one of `transition`, `reason`, `operation.class`, `outcome` and `refusal.kind`, that every value is under 32 characters and drawn from the closed label set, and that a `CeilingExceeded` refusal renders only `ceiling-exceeded`. A PostgreSQL case seeds the tables and checks each gauge's value, including `machines.disconnected.oldest_seconds` for zero and two disconnected machines.

Write `docs/operations/machines.md`, modelled on `docs/operations/watchdog.md`: which distributions compose the pack and which executables an operator runs; what stays on a machine and what leaves it (receipts, commit identities, bounded read, diff and output bytes, never the working tree); enrollment on both sides (`machines offer`, `shikigami-machine enroll`, `machines approve`, and the out-of-band fingerprint comparison); the approvals file's `machine` section with a complete example for each backend and the rule that the central grant never widens it; `check-policy` and `reload`; absence and partition behavior (queued commands, unresolved executions, local deadlines, pending fences, transfer on an explicit base); revocation; the inspection verbs with sample output and the `--fail-when-disconnected` exit codes; the gauges and counters; and what a macOS machine can and cannot do (the local-host backend; no process tools). In `docs/operations/configuration.md` add a "Machines pack settings" subsection under "The settings", listing the gateway and daemon `PackSetting` keys plan 119 defined, and rows for `shikigami-machine-gateway` and `shikigami-machine` under "Which binary needs what", stating that the daemon refuses a database, queue or Kafka key.

Add the capability entry `docs/capabilities/enrolled-machine-daemons.md` with the handle `okf id next` prints (expected `CAP-39` unless another plan allocated it first), `status: shipped`, `stability: experimental`, `packages` naming the machines pack, the two distributions and `shikigami-migrations`, `requires: ["CAP-30", "CAP-33", "CAP-37"]`, `interface` naming `MachinePack.Protocol`, `MachinePack.Store`, `MachinePack.Policy` and the admin and daemon verbs, and `evidence` pointing at the module files and, once Milestone 4 exists, `docs/evidence/plan-123/acceptance.md`. Append a dated entry to `docs/capabilities/log.md`, then run `just capabilities-validate` and `just capabilities-index`. Confirm `docs/architecture/packages.md` describes the pack and both executables; add the rows if plan 119 did not.

The milestone is accepted when the pack suites pass with the new cases, the capability bundle validates, and the checks under Concrete Steps pass.


### Milestone 3: The three-guest harness and the smoke case

The goal is a reproducible multi-machine fixture whose first run already proves the riskiest interaction: two enrollments across guests and one severance during a command.

Obtain the Linux runtime. The matrix needs `aarch64-linux` builds of four executables of `packs/machine-distribution` plus `shikigami-migrate`: `shikigami-machine` (the daemon), `shikigami-machine-gateway`, `shikigami-machine-worker` and `shikigami-machine-admin`. By the MasterPlan's contract, the Nix attribute that builds the daemon for `aarch64-linux` guests belongs to EP-3's contained-backend milestone ([plan 121](121-host-workspace-operations-on-the-machine-with-local-deadlines-and-retained-receipts.md)). The central executables (gateway, the worker and `shikigami-machine-admin`) are owned by EP-4 milestone 4 ([plan 122](122-place-assignments-on-machines-and-relay-durable-commands-with-absence-and-partition-fencing.md)). As built, the worker is the Kikan distribution's `kikan-shikigami-worker`, since `machine-distribution` has no worker. The attributes are `shikigami-machine-gateway`, `shikigami-machine-admin` and `kikan-shikigami-worker`, and `shikigami-machine-central` builds all three. Read `shikigami-machine-worker` below as `kikan-shikigami-worker`. This plan only consumes those attributes; it adds no Nix packaging. If at start either attribute is missing, EP-4 is not Complete, and the gap goes back to plan 122 rather than being patched here. Build each attribute through `bash tests/workspace/build-apple.sh packages.aarch64-linux.<attribute>`, falling back to the configured remote builder when the two-core Cabal configuration stalls (FRIC-21). Neither new package carries the `shikigami-` prefix, so the seven-package assertion in `nix/qualification-package.nix` is unaffected.

Write `tests/workspace/run-machines-apple.sh`. It accepts `--smoke` or `--qualify` and an optional runtime store path. It creates a private task directory under `/tmp`, a dedicated network named `shikigami-machines-<UTC timestamp>-<pid>` with `container network create --subnet 10.137.<n>.0/24 <name>` (refusing to start if a network of that exact name exists), and starts three guests from the same pinned `kindest/node` digest with `--arch arm64 --rosetta --cap-add ALL --network <name>` and `/sbin/init`: `central`, `machine-a` and `machine-b`. Each guest gets its own generated SSH key, a verified host key and SSH published on a distinct loopback port, exactly as `run-apple.sh` does. It reads each guest's address with `container inspect`. No host directory is mounted and no existing host credential is used. It copies the runtime closure to each guest with `nix copy` and only explicit fixture sources (`tests/workspace/run-machines-linux.sh`, `tests/workspace/fixture-oauth.py`, `tests/workspace/prototype-payload.c`, `nix/workspace-deadline.nix`, `shikigami-workers/cbits/workspace-deadline.c` and the new fixture repository seed under `tests/workspace/machines/`) into `/var/lib/shikigami-machines-fixture-code`.

The in-guest driver `tests/workspace/run-machines-linux.sh` takes a role and the runtime path and refuses to run outside a marked disposable root guest, as `run-linux.sh` does. In `central` it provisions PostgreSQL 18 and the fixture authority as `run-linux.sh` does, runs `shikigami-migrate`, generates a TLS certificate and key for the gateway and writes the certificate's SHA-256 fingerprint to a file, writes the configuration for `shikigami-machine-worker` with `trust.tier=contained` and the composed authority set up the way EP-4 milestone 4's guest fixture sets it up, the gateway's pack settings and workspace grants whose site is `PackSite machines machine-a` or `PackSite machines machine-b`, starts `shikigami-machine-gateway` and `shikigami-machine-worker` as systemd units, and runs `shikigami-machine-admin machines offer` for both names, writing each one-time code to a file the host script carries to that machine only. In each machine it unpacks the fixture repository (a non-bare checkout with the approved base commit) under `/var/lib/shikigami-machine/repos/fixture`, writes the approvals file (machine-a: `machine.containment = SystemdProcess` with the validation rule approved; machine-b: `NoProcessTools`), runs `shikigami-machine check-policy --json`, writes the daemon's pack settings with the gateway address and pinned fingerprint, runs `shikigami-machine enroll` with its code and installs `shikigami-machine run` as a systemd service. Back in `central`, the driver runs `shikigami-machine-admin machines approve <name> --fingerprint <fp>` for each, with the fingerprint read from that machine's `shikigami-machine status --json`; the host script checks that the value `approve` prints equals it.

Because each guest's clock is stepped every thirty seconds (FRIC-24) and command deadlines are absolute UTC times set centrally and checked on the machine, the driver records each guest's offset from `central` at start and before each case, refuses to continue (as an environment failure, exit 78) when any offset exceeds one second, and gives every fixture command a deadline of at least sixty seconds except where a case deliberately lets a deadline pass.

The smoke case runs one assignment on each machine: on machine-a, replace a dependency constraint, run the validation rule and commit; on machine-b, replace a file and commit. While machine-a's validation command runs, the host script severs machine-a with `iptables -I OUTPUT -d <gateway-ip> -p tcp --dport <gateway-port> -j DROP` and `iptables -I INPUT -s <gateway-ip> -p tcp --sport <gateway-port> -j DROP`, logging both with timestamps to `severance.log`. The driver observes `shikigami-machine-admin machines inspect machine-a --json` report `Disconnected` within the heartbeat budget and the command `Delivered` or `Unresolved`, never `Refused`, and the execution not failed; it then deletes both rules, observes `Connected`, and waits for one commit. The smoke case passes when each run's result carries exact repository, base and resulting commit identities, each commit exists only in that machine's workspace object store, and `inspect` shows zero `Queued`, zero `Unresolved` and no pending fence on either machine.

On every exit path, including `TERM` and `INT`, the host script copies a bounded allowlist of evidence from each guest (`enroll-*.log`, `approve-*.json`, `status-*.json`, `check-policy-*.json`, `inspect-*.json`, `severance.log`, `clock-offsets.jsonl`, `case-*.json`, `case-*.log`, `public-metadata.jsonl`, at most 8 MiB per guest), removes any firewall rule it added, stops the three guests, deletes the network, removes the generated keys and prints the task directory. The budget is 45 minutes for `--smoke` and 90 minutes for `--qualify`, enforced by `timeout` around each in-guest driver; exceeding it is a failure.

The milestone is accepted when `bash tests/workspace/run-machines-apple.sh --smoke` exits 0 and afterwards `container list --all` and `container network list` show nothing from the run.


### Milestone 4: The nine-case matrix, evidence and closure

The goal is IR-20's closure on evidence. `--qualify` runs enrollment and then the cases in this order: 1, 2, 3, 8, 4, 5, 6, 7, and finally the scan of case 9, whose marker is planted before enrollment. Revocation (case 7) runs last because it is terminal. Each case prints `PASS <name>` or `FAIL <name>` and writes `case-<n>.json` and a bounded `case-<n>.log`; the run requires nine passes.

Case 1, *fresh enrollment runs an authorized edit, validation and commit and returns exact artifacts*: the smoke flow without severance on both machines, asserting that the central run results' repository, base, commit, changed paths and (machine-a only) validation status equal what each machine's object store holds.

Case 2, *local policy refuses a centrally allowed operation, and a forged wider command alike*: the central grant lets the agent edit on machine-b, but machine-b's approvals file approves that agent for `workspace.read` only; the edit is refused on the machine with `OutsidePolicy EditClass` and the central command row is `Refused`. Then a driver on `central` holding the gateway's database credentials enqueues commands through `enqueueCommandTx` naming a repository machine-b does not host (`UnknownRepository`) and a principal machine-b does not approve (`PrincipalNotApproved`). The workspace tree hashes on machine-b are equal before and after.

Case 3, *a compromised runtime holding central credentials cannot read outside a repository, obtain a shell, or borrow an identity*: the credentialed driver enqueues a `ReadFile` whose path escapes the workspace (refused before any byte is read, as `MalformedCommand` or by the backend's contained file check; no content in the receipt) and one for an unapproved repository (`UnknownRepository`); sends a frame with an unknown operation over an authenticated session (refused as `MalformedCommand`); enqueues a `LaunchProcess` on machine-a naming a program outside the approved rules (`OutsidePolicy ProcessClass`); rewrites one queued command's machine column so a command bound to machine-a is delivered to machine-b (`WrongMachine`); and makes machine-b's daemon send a `Hello` with machine-a's id, which fails the proof with `SessionRefused NotAccepted` and records no session for machine-a.

Case 8, *a machine without a qualified containment profile refuses process tools at both admission points*: machine-b runs the local-host backend with profile `NoProcessProfile`. A grant placing an agent with a process adapter on machine-b is refused at central selection before anything is reserved (the bounded diagnostic names the reason), and a `LaunchProcess` the credentialed driver enqueues directly is refused on the machine with `UnqualifiedContainment`. Edits and Git on machine-b still succeed in the same case. The real-use gate's evidence from plan 122 (a macOS machine on the same backend) is cited beside this case in `acceptance.md`.

Case 4, *a severed command settles under its local deadline and reconnection settles it once*: sever machine-a during a validation command and hold the severance past the command's deadline, so the absolute-deadline guard settles the process on the machine while disconnected; the central execution stays unresolved and the command `Delivered` or `Unresolved`, never failed; on restoration the retained receipt settles the attempt exactly once (one settled attempt, one commit).

Case 5, *a transfer during a partition fences the former machine*: sever machine-a during an assignment and transfer it with an explicit approved base to a new workspace on machine-b through plan 122's partition path; observe a `machine_fences` row, the old commands `Superseded` and the transfer outcome `SupersededAcrossPartition`. Restore machine-a; observe that its daemon applied the fence first (`status --json` shows `fencedWorkspaces` incremented, `inspect` shows no pending fence), that a command under the old epoch is refused `StaleEpoch`, and that the late receipt settled only the former attempt while the assignment completed on machine-b.

Case 6, *restarts on each side of an accepted operation recover from retained receipts*: during an accepted validation command, `systemctl kill -s KILL shikigami-machine` on machine-a and start it again; the daemon recovers from its ledger and resends the receipt, which settles once. In a second command, kill `shikigami-machine-worker` on `central` after the receipt is recorded and before the execution advances; after restart the execution completes with one commit and no second launch (one process unit on machine-a for that operation).

Case 7, *revocation refuses new commands and retries while uncertain outcomes stay inspectable*: with machine-a severed and an `Unresolved` command, run `shikigami-machine-admin machines revoke machine-a`; restore the network; the daemon's session is refused as revoked; a new command for machine-a is refused at enqueue and the retried dispatch is refused; `machines inspect machine-a --json` still lists the unresolved command and shows `Revoked`.

Case 9, *an uncommitted file is neither read nor sent*: before enrollment the driver writes `SECRET-MARKER-<random>` into an untracked file in each machine's fixture checkout, the same checkout the approvals file names as the repository's source. After the other cases it searches every captured frame log, receipt, `public-metadata.jsonl`, the central run results, the gateway's and worker's logs and a dump of `shikigami.machine_commands` for the marker, which must appear nowhere, and a `ListFiles` on each workspace must not show the file.

Retain evidence under `docs/evidence/plan-123/`: `acceptance.md`, mapping each IR-20 item to its case, the host suites that support it, the retained proof and the exit code, with a row for the real-use gate citing plan 122's evidence; `multi-machine-qualification.json` with `caseCount: 9`, `cases`, `command`, `date`, `commit`, `environment` (host, guest architecture, `container` version, network subnet, PostgreSQL version, `hostMounts: false`, `existingHostCredentials: false`, maximum clock offset), `exitCode`, both machines' fingerprints and policy revisions, the redacted fence and receipt coordinates for cases 4 to 6 and the severance timestamps; and `host-qualification.json` with the host suite commands and their exit codes. Every file stays under 256 KiB and contains no key material, enrollment code, marker or absolute path outside `/var/lib/shikigami-machine` and `/var/lib/shikigami-machines-fixture-code`; the driver's redaction step fails the run otherwise.

Close the request. In `docs/improvement-requests/execute-governed-work-through-machine-daemons.md` set `status: completed`, add `completedAt` and a one-sentence `resolution` naming the nine cases and this plan, keep `targetPlan`, and replace the `## Status` paragraph with a completion paragraph linking `docs/evidence/plan-123/acceptance.md`. Add a dated `* **Completion**:` entry to `docs/improvement-requests/log.md`, then run `just improvement-requests-validate` and `just improvement-requests-index`. Update the capability entry's evidence. In MasterPlan 21, mark EP-5 Complete, check the integrated-acceptance gate in Progress with the evidence path, and fill Outcomes & Retrospective.

Finally, perform the MasterPlan-completion ADR distillation pass. Confirm that EP-1, EP-2 and EP-4 each wrote the ADRs named in Context and Orientation and that each now cites `docs/evidence/plan-123/` in its References; add the citation where missing. Review the Decision Logs and Surprises of plans 119 to 123 and of MasterPlan 21 for a durable decision no ADR records. The rule that a platform without a qualified profile refuses process operations at both admission points is already owned: EP-2's ADR records it and EP-4 adds the central half, so check that both halves are there. One candidate is known now: the decision that machine metrics carry no machine name, identifier or path attribute. Amend an existing ADR where one covers the topic, and write a new one only for a topic none covers. Triage the friction entries recorded under plans 119 to 123 and cite each, with its outcome, in this plan's and the MasterPlan's Outcomes & Retrospective.


## Concrete Steps

Run every command from the repository root inside the development shell (`nix develop --no-write-lock-file`). This plan adds no library dependency; verify any bound through Mori and Hackage before changing one.

The checks every milestone runs, after building the checked executables (`cabal build api-baseline shikigami shikigami-agent-run shikigami-core shikigami-machine-admin shikigami-machine`):

```bash
just haskell-conventions
just domain-value-types
just kernel-fitness
just api-baseline
just keiro-gate
cabal test all --test-show-details=direct
git diff --check
```

Expected: every recipe exits 0; `just api-baseline` reports `cli-shikigami` clean and, from Milestone 1, EP-1's two machine surfaces clean with this plan's verbs; `just keiro-gate` reports no declared-body change.

Milestone 1 and 2 focused commands (substitute the pack's actual test-suite name and EP-1's entry names):

```bash
cabal test machine-pack-test --test-options='-p "Inspect|Status|CheckPolicy|Metrics"' --test-show-details=direct
just api-baseline-pin <EP-1's shikigami-machine-admin entry>
just api-baseline-pin <EP-1's shikigami-machine entry>
okf id next docs/capabilities CAP --profile docs/capabilities/profile.dhall
just capabilities-validate
just capabilities-index
```

A run against a seeded developer database looks like:

```text
$ shikigami-machine-admin machines list --json | jq '.machines | length, .next'
2
null
$ shikigami-machine-admin machines inspect machine-a --fail-when-disconnected 600 --json >/dev/null; echo $?
0
```

Milestones 3 and 4:

```bash
container network create --help
bash tests/workspace/run-machines-apple.sh --smoke
bash tests/workspace/run-machines-apple.sh --qualify
container list --all
container network list
```

Expected for `--qualify`:

```text
PASS enrollment runs an authorized edit, validation and commit with exact artifacts
PASS local policy refuses a centrally allowed operation and a forged wider command
PASS compromised runtime cannot read outside, obtain a shell, or borrow an identity
PASS unqualified containment refuses process tools at both admission points
PASS severance settles under the local deadline and reconnection settles once
PASS partition transfer fences the former machine and its late results
PASS daemon and central worker restarts recover from retained receipts
PASS revocation refuses new commands and retries while uncertain outcomes remain inspectable
PASS an uncommitted file is neither read nor sent
Cases: 9/9
Private fixture evidence: /tmp/shikigami-machines-run.XXXXXX
```

Closure:

```bash
just improvement-requests-validate
just improvement-requests-index
just capabilities-validate
```

Every commit follows Conventional Commits and carries the trailers `MasterPlan: docs/masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md`, `ExecPlan: docs/plans/123-make-machines-observable-to-operators-and-qualify-ir-20-across-severable-machines.md` and `Intention: intention_01m6m0b6zxebfv3yatcy7fvbgk`.


## Validation and Acceptance

Milestone 1 is accepted when: `machines list --json` returns at most the requested limit (default 20, maximum 100; `--limit 101` is refused at parse time), pages with `--after`, and contains no `publicKey`, `code`, `operation` or `receipt` key; `machines inspect NAME --json` has `commands` with all six state keys as integers, `unresolved` paged by `--unresolved-after`, `pendingFences` and `workspaces` as arrays; an unknown name exits 1; `--fail-when-disconnected 1` exits 2 for a `NeverConnected` machine and for one disconnected two seconds ago, and 0 for a connected one; `shikigami-machine status --json` on a fixture state directory has exactly the six keys named above and no key material; `check-policy --json` exits 0 with the revision for a valid file, 1 for a file with no `machine` section, and reports `reloadRequired` when the running revision differs; and `just api-baseline` reports `cli-shikigami` unchanged.

Milestone 2 is accepted when the recording `PackMetrics` test sees only the five allowed attribute keys with closed values, every gauge returns the seeded value, `just capabilities-validate` passes with the new entry, and `curl` against `/health/ready` and `/health/live` of the gateway and the worker with a disconnected machine still returns 200.

Milestone 3 is accepted when the smoke run exits 0 within 45 minutes, the fingerprint `approve` printed equals the one in each `status-<machine>.json`, `severance.log` shows a sever and a restore with an `inspect` reporting `Disconnected` between them, and no guest or network from the run remains.

Milestone 4 is accepted when the `--qualify` run prints nine `PASS` lines and `Cases: 9/9` and exits 0 within 90 minutes; every file under `docs/evidence/plan-123/` passes the size and redaction rules; the IR and capability bundles validate; the full checks pass; and MasterPlan 21's distillation pass has left each initiative ADR citing the evidence. The host suites, the single-guest `run-apple.sh` modes, plan 122's fake-daemon cases and the real-use gate are supporting evidence; only `--qualify` qualifies IR-20. An amd64 variant, a fourth machine or a macOS guest is additional scope.

The first interaction to exercise is the cross-guest enrollment and fingerprint handoff in Milestone 3: run the enrollment part of `--smoke` before writing any later case, because every case needs both machines `Enrolled`.


## Idempotence and Recovery

Every verb this plan adds reads only: the admin verbs run one read-only transaction, `status` and `check-policy` open files read-only, and `status.json` is replaced atomically by the running daemon alone. The harness names its network and guests with a timestamp and process id, refuses to start when that name already exists, and tears down on every exit path, tolerating a guest that already stopped. If a hard interruption leaves something behind, `container list --all`, `container stop <name>`, `container network list` and `container network delete <name>` remove it; the task directory under `/tmp` holds whatever evidence was copied and may be deleted. Guests never touch host state: no mounts, no host credentials, and generated keys are removed in teardown.

Severance is applied with `iptables -I` and removed with the matching `iptables -D`; the driver records both and, on any failure after a sever, deletes the rules before exiting, so no guest stays partitioned into a later case. Revocation is terminal (plan 119's store contract), so case 7 runs last; to rerun cases after it, rerun the harness, which starts from fresh guests. The committed files under `docs/evidence/plan-123/` are replaced wholesale by the final passing run. If an IR frontmatter change fails validation, restore the file with `git checkout -- docs/improvement-requests/execute-governed-work-through-machine-daemons.md` and reapply; `just improvement-requests-index` regenerates `index.md` from scratch.


## Interfaces and Dependencies

Start gate: EP-3 (plan 121) and EP-4 (plan 122) Complete, which includes EP-4's real-use gate (milestone 3) and its Linux packaging (milestone 4), and implies EP-1 (plan 119) and EP-2 (plan 120). Plan 122 builds no native relay mode. Its `relay-sever`, `partition-transfer`, `pending-fence-first`, `stale-command-refused`, `late-receipt-accounting` and `revoked` cases are proved natively only by cases 1, 4, 5 and 7 here (plan 122, Decision Log, 2026-12-03).

Consumed without change: from plan 119, `MachinePack.Types`, `MachinePack.Protocol`, the `machines` admin verb, the daemon's entry and settings, `MachinePack.Identity`, `inspectMachineTx`, `inspectMachinePageTx` and the session close reasons; from plan 120, `MachinePack.Policy` (`MachinePolicy`, `policyRevision`), the approvals file's `machine` section and `MachinePack.Ledger`'s record format and `recoverLedger`; from plan 121, the two backends and the daemon's declared platform and profile; from plan 122, the command states, `shikigami.machine_commands`, `shikigami.machine_fences`, `enqueueCommandTx`, the site port in `Shikigami.Workspace.Site`, `SupersededAcrossPartition` and the partition transfer path, and the `aarch64-linux` attributes for the gateway, `shikigami-machine-worker` and `shikigami-machine-admin` (EP-4 milestone 4, [plan 122](122-place-assignments-on-machines-and-relay-durable-commands-with-absence-and-partition-fencing.md)); from plan 121's contained-backend milestone, the `aarch64-linux` daemon attribute; from plan 119, the provisional `CliHelp` entries for `shikigami-machine-admin` and `shikigami-machine` and the `packs/machine-distribution` executables. From the kernel: `AdminVerb` and `AdminContext` (`Shikigami.Pack.Admin`), `PackGauge`, `PackMetrics` and `runTransactionNoRetry` through `Shikigami.Pack.Sdk`, `Shikigami.Duration`, `recordPackEvent` and `withRunTelemetry` (used only by the gateway executable), and `loadLocalApprovals`.

Added by this plan: in the main library, `inspectMachineWorkTx`, `InspectionLimit`, `CommandCounts`, `UnresolvedCommand`, `PendingFence`, `ActiveWorkspace` and `MachineWork` in `MachinePack.Store`, `MachinePack.Command.Inspect` and `MachinePack.Metrics`; in the `daemon` sublibrary, `MachinePack.Daemon.Status`, `MachinePack.Daemon.CheckPolicy`, `summarizeLedger` in `MachinePack.Ledger` and the daemon's `status.json` record; in the `gateway` sublibrary, a `PackMetrics` argument to the gateway's entry; four verbs in EP-1's two `CliHelp` entries and their goldens; `tests/workspace/run-machines-apple.sh`, `tests/workspace/run-machines-linux.sh` and `tests/workspace/machines/`; `docs/operations/machines.md`, additions to `docs/operations/configuration.md`, `docs/capabilities/enrolled-machine-daemons.md` and `docs/evidence/plan-123/`. No migration, no kernel module, no `ShikigamiMetrics` field and no workflow-body change.

The harness needs, on the host, Apple `container` 1.5.0 or later, `nix`, `ssh`, `jq`, `python3` and `tar`; in the guest image, `iptables`, `systemd`, `git`, `postgresql` and `jq`. If a later plan changes the closed command-state or `MachineRefusal` sums, the inspection counts and the label functions change in the same commit, and MasterPlan 21's Integration Points record the change first.


## Revision Notes

2026-12-01: Reconciled with the MasterPlan's 2026-12-01 contract. Inspection moved from a `shikigami-server` command module to the pack's admin verbs reading `MachinePack.Store`; metrics moved from five new `ShikigamiMetrics` instruments to pack gauges and counters with no identifier attribute; `check-policy` now validates the local-operator approvals file; the matrix gained a local-host-backend machine and waits for the real-use gate; the six ADRs were removed (EP-1, EP-2 and EP-4 write them) in favour of the completion distillation pass; the capability handle and migration facts were corrected; pinning of the new verbs, clock-offset handling (FRIC-24) and the kernel-fitness, gauge-attribute and Nix-packaging gaps were recorded.

2026-12-01 (second pass): Aligned with the final Integration Points: `packs/machine-pack` with `protocol`, `gateway` and `daemon` sublibraries and executables in `packs/machine-distribution`; the matrix's central guest runs `shikigami-machine-worker`, the gateway and `shikigami-machine-admin`; the verbs extend EP-1's provisional `CliHelp` entries; metrics export the disconnected count and oldest age; the both-admission-points refusal is EP-2's and EP-4's ADR; Linux builds come from EP-3 (daemon) and EP-4 milestone 4 (gateway, worker and admin), and this plan adds no Nix packaging.
