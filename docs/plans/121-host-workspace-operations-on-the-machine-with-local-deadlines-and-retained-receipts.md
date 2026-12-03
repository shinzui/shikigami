---
id: 121
slug: host-workspace-operations-on-the-machine-with-local-deadlines-and-retained-receipts
title: "Host workspace operations on the machine with local deadlines and retained receipts"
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
      note: "Milestone 1 needs neither EP-1 nor EP-2 and could run first; executor shape disagrees with plan 120; FenceOwner must settle running processes."
  revisions:
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-02T00:00:10Z
      mode: "update"
      note: "Reconcile with ADR 0135: local-host backend first for the real-use gate, Physical extraction unblocked, contained backend second"
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-02T06:12:52Z
      mode: "implement"
      note: "M1 local-host backend: Steps, Host, Host.Local, HostSpec"
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-02T20:04:01Z
      mode: "implement"
      note: "Milestone 2: Physical sublibrary, architecture case, cohort repair"
---

# Host workspace operations on the machine with local deadlines and retained receipts

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

This plan is EP-3 of [MasterPlan 21](../masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md). It makes an enrolled machine actually do governed work. After it, the `shikigami-machine` daemon running on a second computer executes the workspace commands its local policy has admitted: it resolves the approved base in its own Git object store, makes a private copy of the repository at that commit and reports the commit and the repository's instruction files back, reads, lists and replaces files in that copy, reports Git status and diff, makes a commit, fences a former owner, and cleans up. It writes every result (a *receipt*) to its own disk before sending it, and it sends every unacknowledged receipt again each time a new session opens, until the central runtime acknowledges it. It never reads a file the machine's operator has changed but not committed.

There are two ways the machine does that work, called *backends*. The **local-host backend** runs on every platform, including macOS, and is built from the local-operator adapters that already run on the operator's Mac (`shikigami-core:local-host`, [ADR 0125](../adr/0125-host-process-adapters-live-in-a-public-local-host-sublibrary.md)). It hosts provisioning, edits and Git, and refuses process tools. The **contained backend** runs only on a Linux machine whose operator has qualified a systemd containment profile. It reuses the supervised Linux implementation that the single-host deployment uses today, and adds supervised validation commands with a local absolute deadline and whole-cgroup cancellation that hold even when the central connection is gone.

The local-host backend comes first because it is what the initiative's real-use gate needs. That gate is EP-4 milestone 3: one real declared agent, run by `shikigami-agent-run` under the local-operator tier on the operator's Mac, completes an edit and a commit on a second real Mac through the daemon. Milestone 1 of this plan, **the local-host backend**, is that daemon side. You can see it working on one Mac: the pack's test suite starts the real daemon (built from `packs/machine-distribution`) against a protocol-speaking fixture driver on the loopback interface, sends it bound commands over a fixture Git repository, and prints passing cases for provisioning at the approved commit, read, list, replace, status, diff and commit, a receipt retained before it is sent, a daemon killed between retaining and sending that resends exactly one receipt on reconnection, and a planted uncommitted file that never appears in the private copy, the ledger or any frame.

Milestone 2, **the `Physical` extraction**, moves the database-free physical steps of the stock supervisor into one module with explicit inputs, in a public sublibrary `shikigami-workers:physical`, so that the daemon can call them without linking any code path that touches PostgreSQL. It needs nothing from this initiative and may run at any time, including before EP-1. Milestone 3, **the contained backend**, uses that module on a Linux machine, defines the process payloads `LaunchInput` and `ProcessOutput`, adds a Nix attribute that builds the daemon for `aarch64-linux` guests, and is qualified in a disposable Apple container with `bash tests/workspace/run-apple.sh --machine`. Milestone 4, **restart and recovery**, proves that a daemon killed at each side of an accepted process command settles it exactly once and never launches it twice.


## Progress

- [x] Milestone 1, the local-host backend (needs EP-2 Complete). `MachinePack.Host` in `machine-pack:daemon` executes admitted provisioning (resolving the base selector on the machine and returning the commit and instruction bundle), read, list, replace, Git status, diff and commit, fence, write admission and cleanup through `shikigami-core:local-host` on a bounded pool; every receipt is in the ledger before `sendReceipt`; unacknowledged receipts are resent from `onSessionOpened`, the only resend path; a retried `FenceOwner` for the same transfer is answered from the ledger; admitted commands without a receipt are re-executed idempotently at start; and the pack's `MachineHost` tests, run on macOS against the fixture driver, pass including the uncommitted-file case. This milestone unblocks EP-4 milestone 3. Done 2026-12-01, with the in-process check the Decision Log records: `MachinePack.HostSpec` (9 cases) drives the real handler, host, local-host backend and ledger over a real Git repository, and the pack suite passes (116 cases). The executable-level fixture driver and the `SIGKILL` restart are deferred; the EP-4 Milestone 3 real-use gate is the first end-to-end run of the daemon.
- [x] Milestone 2, the `Physical` extraction (no prerequisite). The public sublibrary `shikigami-workers:physical` holds `Shikigami.Workspace.Physical` and the database-free physical modules; the stock supervisor and adapters perform their filesystem, Git and systemd IO through it; `shikigami-workers-test` passes unchanged; `bash tests/workspace/run-apple.sh --prototype`, `--git` and `--workspace-gates` pass with ten, thirteen and twenty-two cases; and the package-architecture suite proves the sublibrary has no database dependency. Done 2026-12-02 (`bb0991c1`, with the qualification repair `8df85a91`): `cabal build all` and the worker suite (167 workspace cases) pass; the architecture case `the workers' physical sublibrary cannot reach the database` passes, and fails when a store import or `hasql` is planted; on the rebuilt Linux runtime `--prototype` passed 10 cases, `--git` 13, and `--workspace-gates` 22. Two earlier workspace-gates runs each lost one case to an intermittent authority refusal that is not in the moved code (FRIC-143); the focused `--workflow-only` (3) and `--continuing-only` (7) modes also passed.
- [x] Milestone 3, the contained backend (needs Milestones 1 and 2). `LaunchInput` and `ProcessOutput` have their checked behavior, `packages.aarch64-linux.shikigami-machine` builds the daemon for Linux guests, and on a Linux machine with a `SystemdProcess` containment section, the daemon runs admitted edits, Git, integration and `LaunchProcess`, `ObserveProcess` and `CancelProcess` through `Physical`, under the envelope's absolute deadline and whole-cgroup settlement, including while disconnected; `FenceOwner` settles every running cgroup in the workspace before fencing; and `bash tests/workspace/run-apple.sh --machine` passes its contained cases. Done 2026-12-03. The work landed in these commits:
  - `13ff126f` adds `noOutput` and `boundedOutput`, and `Backend.run` now answers `Finished` or `Settling`, so a launch's wait runs outside the workspace lock.
  - `a2c45621` gives `Physical` explicit-input forms: `allocateWorkspaceAt`, `ManagedAccount` with `inspectAccount` and `createAccount`, and a launch record that may omit routing.
  - `d94cf103` adds `MachinePack.Host.Contained`, with `ContainedSpec` covering the rule translation, plus `captureTreeAt`.
  - `489e3960` makes the daemon choose the contained backend for `SystemdProcess`, which requires `machines.daemon.processImage`.
  - `0495d59b` adds `packages.<system>.shikigami-machine` with the collector and the deadline guard, `legacyPackages.<system>.shikigamiProcessImage`, and `shikigami-machine containment`.
  - `2d53f040`, `7117b747`, `376934d4` and `d2320166` fix the defects that the Linux rehearsal and the qualification found (Surprises & Discoveries).

  The acceptance evidence is `bash tests/workspace/run-apple.sh --machine` on the runtime built at `50ff26f6`, which passed all eight contained cases (Outcomes & Retrospective). That runtime is the `x86_64-linux` build from the configured remote builder, run in the arm64 guest under translation. The native attribute builds too: on 2026-12-03, `bash tests/workspace/build-apple.sh packages.aarch64-linux.shikigami-machine` printed `PASS Apple Linux build: packages.aarch64-linux.shikigami-machine` (output `04fln0h09vlcl5ci8ycgfimcq53ys8vl-shikigami-machine-0.1.0.0-dirty`, with the collector and the deadline guard) from `5bc56e02`, without the two-core stall of FRIC-21. Integration is deferred (Decision Log, 2026-12-02); both backends refuse it. A local-operator run on the Mac also used a contained Linux machine end to end, through edit, approved rules, refusals, status and a commit (plan 122, Artifacts and Notes).
- [x] Milestone 4, restart and recovery (needs Milestone 3). A daemon killed between process completion and receipt send, and between ledger write and send, yields exactly one receipt and no second launch after restart; a launch record with no unit and no collector evidence after a reboot stays `Unresolved` and is never relaunched; the full `--machine` mode passes all its cases; and the existing native matrices still pass unchanged. Done 2026-12-03, accepted in process as the Decision Log records. The `--machine` mode on the runtime built at `50ff26f6` passed all eight cases. The restart cases are a launch whose deadline passed while no daemon ran, which settled as timed out at the next start, and a launch resumed under a restarted daemon, which settled once with the payload's launch counter unchanged. `HostSpec` covers a receipt retained and not sent. `abandonedLaunch` (`ContainedSpec`) settles a launch from an earlier boot as unresolved without relaunching it. On the same runtime the existing matrices passed unchanged: `--prototype` 10 cases, `--git` 13 and `--workspace-gates` 22. The `--git` run and the `--workspace-gates` run each passed only after reruns: one `--git` run and three `--workspace-gates` runs each lost one case to FRIC-143's `proof_rejected` "restriction failed", and no other failure occurred.


## Surprises & Discoveries

- 2026-12-01, while revising this plan against the tree at `b3cb6342`. `just kernel-fitness` (`shikigami-core/test/Shikigami/KernelBoundarySpec.hs`, `outOfCoreViolations`) refused three things the first reconciled contract assumed: a `shikigami-` package name under `packs/` (`PrefixedOutOfCorePackage`), executables in a pack package (`PackShipsExecutable`), and a pack main library depending on anything but `shikigami-core:flow-sdk` and `shikigami-core:pack-sdk` or on `wai`/`warp` (`PackEscapesSdk`). Named sublibraries other than `bodies` are not checked, which `packs/kikan-shikigami-binding`'s `intake` sublibrary relies on. The MasterPlan's Integration Points were revised the same day: the pack is `packs/machine-pack` with sublibraries `protocol`, `gateway` and `daemon`, and the executables live in the library-less `packs/machine-distribution`. This plan follows that layout.
- 2026-12-01, same check. The physical modules split cleanly by their imports. `ContainedFile`, `GitObjects`, `GitCapture`, `Git`, `Systemd`, `Allocation` and `Integration` (all in `shikigami-workers/src/Shikigami/Workspace/`) import no Hasql, Kiroku, `Shikigami.App`, `Shikigami.Authority` or store module; their only Shikigami imports are core value modules. `Collector` imports `Kiroku.Store.Transaction`, `Shikigami.App` and `Shikigami.Workspace.ProcessStore` for one function, `reconcileCollector :: AppEnv -> …`, called by `Supervisor` (line 306) and `WorkspaceProcessStoreSpec`. `Provision` imports `Hasql.Transaction`, `Kiroku`, `Shikigami.App`, `Shikigami.Authority`, `ResourcesStore`, `ProcessProfileStore`, `Workspace.Store` and `Workspace.Profile` (itself database-bound); only its native identity, marker and copy steps are physical. `Cleanup` is database-bound except its directory removal. The workers main library depends on `hasql`, `hasql-pool`, `hasql-transaction`, `kiroku-store`, `pgmq-hasql`, `keiro-pgmq` and `shikigami-migrations`. `shikigami-core` itself owns PostgreSQL stores and depends on `hasql`, so no daemon can keep Hasql out of its link closure; the guarantee this plan can give is about code paths and dependencies of the daemon-side components, stated in the Decision Log.
- 2026-12-01, same check. The local-host adapters (`Shikigami.Workspace.Local.Adapters`) cannot be called as they are by a daemon: every tool body asks the run's `Authority` and appends to the run's `ActionRecord` before any IO, takes model JSON input, caps reads at 256 KiB and computes digests under `shikigami.local-content/1`. `openRunWorktree` derives the worktree from a `WorkflowId` and uses the approvals entry's `base` text, not an exact commit from a command. The daemon needs the same steps without the authority, at an exact commit, keyed by a workspace, with the Integration Points' 1 MiB bound and the protocol's `FileReceipt` digests. Milestone 1 therefore adds an authority-free step module to `local-host` that both the adapters and the daemon call.
- 2026-12-01, same check. `git worktree add` runs the source repository's `post-checkout` hook, `git commit --no-verify` still runs `post-commit`, and `git status` runs a configured `core.fsmonitor` program. On a machine without process tools those would be process execution the policy never admitted. The daemon's Git invocations override them (Decision Log).

- 2026-12-01, while implementing Milestone 1. Hooks, the file-system monitor, signing, external diff programs and text conversion are all disabled per invocation. A filter driver configured in the source repository (`filter.<name>.clean` and `.smudge`, for example Git LFS) still runs during `git worktree add` and `git add`, because it can only be turned off by name. That is a program the operator installed and configured, not one the central runtime names. It is recorded here, not prevented.
- 2026-12-01, same work. The ledger owns `<state>/workspaces/` and decodes every file there at start, so a worktree directory under it would make recovery refuse to start. The host keeps its worktrees and instruction digests under `<state>/host/`.
- 2026-12-02, while implementing Milestone 2. No `run-apple.sh` mode could build since 2026-11-16: the workspace fixture links `kikan-shikigami-binding`, which the frozen cohort did not contain, and the Nix project lacked `cabal.project`'s `kioku-core` `allow-newer` (FRIC-141). The fixture's `Adaptive.hs` also no longer compiled (FRIC-138). The script prints nothing in that case, because its cleanup removes the build log; build `packages.x86_64-linux.shikigami-workspace-prototype` directly to see the error. Once it built, every launch was refused: the runner still started the stock supervisor, which has had no authority since the Kikan-En authority moved into `packs/kikan-shikigami-binding` on 2026-11-16, and the stock binary rejects the `authorization.actions` configuration it would need. The runner now starts the Kikan distribution's supervisor. The remote builder's disk also filled during the rebuild (FRIC-142).
- Found by plan 122's real-use rehearsal (2026-12-01): `worktreeDiff` ran `git diff HEAD`, which leaves out untracked paths, so a diff showed nothing for a file the run had created. The central local host had the same gap. `worktreeDiff` now records untracked, unignored paths as intended additions in the worktree's own index before diffing, and the central adapter calls it. `worktreeStatus` sorts its paths, because Git lists untracked ones after tracked ones. Tests: `MachineHost`'s Git case and `local host`'s commit case.

- 2026-12-02, while accepting Milestone 2. In the translated Apple guest, about one run in two loses one case to `proof_rejected`, at a different case each time. The binding now logs the reason, which is `restriction failed`. En authorizes a proof's restrictions with biscuit-haskell's default limits, whose time limit is 1 ms, and a translated guest sometimes exceeds it (FRIC-143). The fix belongs in En, `mori://shinzui/en`. Until then a failing gate run should be read for this reason before it is treated as a regression. Milestone 3's `--machine` mode is exposed to the same refusal.

- A rehearsal of `workspace.exec` from a local-operator run on the Mac against a real Linux machine found four defects in the contained backend. The machine was a disposable Apple container running the Nix-built daemon as root under systemd, with a Nix-built arm64 process image (2026-12-03). None of the four showed in the macOS suite, and the in-process Linux fixture had not yet reached an edit or a launch after the changes that caused them. All four are fixed, with tests:
  - **Every read and edit refused.** They asked the contained file layer for 64 MiB, above its 1 MiB ceiling for model reads, so all were refused as `path-unavailable`. They now read at most 1 MiB, and a larger file is refused as `ceiling-exceeded` (`ContainedSpec`, and the fixture's edit case).
  - **Every first launch reported corrupt.** `loadRecord` treated an absent launch directory as a corrupt record, so every first launch reported `machine.host.record_corrupt`. An absent directory now means no launch; anything else unreadable, a symbolic link included, is still corrupt (`ContainedSpec`).
  - **The daemon reconnected instead of stopping.** On a corrupt record, `LedgerFailure` was an ordinary exception, so the session loop's `trySync` caught it and the daemon reconnected. It is now asynchronous, so `run` exits 13 as documented.
  - **A corrupt record settled its command.** The command was settled with an `unresolved` receipt. It is now held with no receipt until the daemon stops, and is examined again at the next start (`HostSpec`).

- The second rehearsal (2026-12-03) ran `check`, `contain` and `slow` as intended: exit 0 with output, uid 61002 with a read-only `/etc`, a writable `/scratch`, no host and no network, and a deadline expiry. A `timeoutSeconds` of 4000 and an unapproved rule were both refused. It then found a fifth defect. Contained Git status, diff and commit passed `captureTreeAt` the parent of the workspace (the backend's shared 755 root) as the private root, so every capture was refused and each call settled `unresolved`. The capture root is now the workspace's own directory. Each `Unresolved` the backend returns now logs `machine.host.contained.unresolved` with the step and the error's constructor, because the receipt alone did not say which of a dozen steps failed.

- The first runs of `run-apple.sh --machine` (2026-12-03) found three more contained-backend defects and two fixture defects. None showed in the macOS suite. All are fixed, and the last run passed all eight cases.
  - **A cancelled launch settled as exited.** The collector reports `ProcessCancelled` only when the launch directory holds a `cancel` marker. The stock supervisor writes that marker before stopping the unit; the contained backend did not, so cancellation settled with the stopped guard's exit status. `CancelProcess` now writes it first (`markCancelled`, `ContainedSpec`).
  - **A launch abandoned by a reboot waited forever.** `processView`'s comment promised that a launch with no collector evidence is unresolved once it is from an earlier boot or a minute past its deadline. The code only read `unresolved.json`. `abandonedLaunch` now decides it (`ContainedSpec`). This is Milestone 4's reboot clause.
  - **A command with a malformed binding digest stopped the daemon.** A process view must carry a SHA-256 binding digest, so a launch admitted with any other value could not have its receipt retained. The ledger reported the frame refusal as `LedgerRecordTooLarge`, and the daemon stopped. Admission check 1 now refuses such a command as `malformed-command` (ADR 0139 amended, `AdmissionSpec`). The central runtime always sends a real digest; the fixtures did not.
  - **The fixture dispatched at the initial revision.** Admission check 1 refuses a tool dispatch at the initial generation, so the fixture's first edit was refused as `malformed-command`.
  - **The fixture hid its failures.** It printed only IO errors and discarded host events, so each failure cost another runtime rebuild to name (FRIC-144). It now prints the outcome, the exception type, the exit status, host events and fatal errors.

## Decision Log

- Decision: `Shikigami.Workspace.Physical` is the single physical seam for the supervised Linux path. The stock supervisor, the file and Git adapters, the integration adapter and the contained backend all perform filesystem, Git object and systemd IO only through it; no second copy of a supervised physical step is written for the daemon.
  Rationale: The daemon may hold no database credential, so the existing adapters cannot run on a machine. Extracting the steps they already perform keeps one qualified implementation of contained replacement, Git object writing and whole-cgroup settlement, and the plan 96 native matrix proves the refactor did not change behavior.
  Date: 2026-11-04

- Decision: A receipt is written to the daemon ledger with fsync and atomic rename before it is sent, and every unacknowledged receipt is resent on each new session until the gateway acknowledges it.
  Rationale: [ADR 0060](../adr/0060-safe-recovery-spends-new-attempts-and-retains-independent-receipts.md) makes a lost acknowledgement unknown until the retained receipt settles it. A receipt only in memory would be lost by a restart, and a receipt sent before it is retained could be acknowledged centrally and then forgotten locally.
  Date: 2026-11-04

- Decision: A platform without a qualified containment profile hosts provisioning, edits and Git but refuses `LaunchProcess`, `ObserveProcess` and `CancelProcess` with `UnqualifiedContainment`. There is no weaker process backend.
  Rationale: The request forbids silent fallback to weaker isolation. Git runs a trusted helper with controlled arguments, so it needs no containment profile.
  Date: 2026-11-04

- Decision: Reconcile with ADR 0135 and the 2026-12-01 Integration Points. The plan has two backends and four milestones: the local-host backend first (Milestone 1, needs EP-2, unblocks EP-4 milestone 3), the `Physical` extraction (Milestone 2, no prerequisite, may run first), the contained backend (Milestone 3), and restart and recovery (Milestone 4). Every machine module is under the pack's `MachinePack` root; nothing is added under `Shikigami.Machine`.
  Rationale: The user decided on 2026-12-01 that the machine concept is a pack, that the local policy is the local-operator approvals file ([ADR 0136](../adr/0136-a-machine-local-policy-is-the-local-operator-approvals-file.md)), and that a real-use gate on two Macs precedes hardening. The contained file adapter is Linux-only (`shikigami-workers/cbits/workspace-files.c` returns `-78`, unsupported, outside `__linux__`), so a Mac can only be served by the local-host backend. The extraction refactors only the stock supervisor (MasterPlan finding 9).
  Date: 2026-12-01

- Decision: The contained backend links the physical modules through a new public sublibrary, `shikigami-workers:physical` (`shikigami-workers/physical/`), not the workers main library. The sublibrary depends on no `hasql`, `hasql-pool`, `hasql-transaction`, `kiroku-store`, `pgmq-hasql`, `keiro-pgmq` or `shikigami-migrations`, and its modules import no `Shikigami.App`, `Shikigami.Authority`, `Hasql.*`, `Kiroku.*` or module whose name ends in `Store`. The pack's `machine-pack:daemon` sublibrary depends on `shikigami-workers:physical` and `shikigami-core:local-host` and never on `shikigami-workers`. The requirement recorded for ADR 0135 is: the daemon links no database client code path that it would use. Linkage of `hasql` itself through `shikigami-core` is unavoidable and accepted; the `daemon` sublibrary's modules and the daemon executable import none of `MachinePack.Store`, `Shikigami.App`, `Hasql.*`, `Kiroku.*` or a `*Store` module, which a pack test checks, and EP-1's daemon refuses to start with database, queue or Kafka settings.
  Rationale: ADR 0135 says the first milestone adding the contained backend records this choice. Linking the main library would pull the worker's queue, telemetry-export and HTTP-server stack into every distribution that composes the pack, and would leave the "no database path" promise as a convention. A sublibrary makes Hasql and Kiroku unnameable in the physical code, is the shape ADR 0125 already uses for `shikigami-core:local-host`, and keeps [ADR 0039](../adr/0039-deployment-roles-share-a-frozen-cabal-source-closure.md)'s seven packages. The extraction milestone creates the sublibrary because it is where `Physical` lives; the contained backend milestone is the first to link it from the pack.
  Date: 2026-12-01

- Decision: The local-host backend provisions each workspace as a separate Git worktree on a run branch at the commit it resolves from `Provision`'s base selector in the approved repository's object store, created by `git worktree add` under the daemon state directory. The resolved commit is recorded in the ledger and reused on every replay. It never uses the `InPlace` placement, whatever the approvals entry says, never opens the source checkout's working tree or index, and runs every Git command with hooks disabled (`-c core.hooksPath=/dev/null`), fsmonitor off (`-c core.fsmonitor=false`) and commit signing off.
  Rationale: IR-20 acceptance 9 requires that an uncommitted file is neither read nor sent. `git worktree add <path> <commit>` writes the new directory from the commit's tree objects and gives it its own index, so the source's modified, untracked and staged files are not reachable from it. `InPlace` would make the private copy the operator's own checkout. Hooks and fsmonitor would run programs on a machine that admitted no process tools.
  Date: 2026-12-01

- Decision: Commands for one workspace run one at a time under a per-workspace lock, and every command re-reads the workspace's fence under that lock before any effect, refusing with `StaleEpoch` if its epoch is now below the retained `fencedBelow`. `FenceOwner` on a connected machine takes the same lock, settles every running process cgroup in the workspace (none on the local-host backend), then writes the fence to the ledger with `fencedBelow` equal to the transfer's `newEpoch`, then answers `Fenced (FencedAndSettled proof)`. A fence that arrives in `Welcome` or as a `Fence` frame is written to the ledger before the client handles the next frame; the host then cancels the workspace's running processes in the background.
  Rationale: This is the Integration Points rule ("Fencing a connected machine", "Ledger-only fence") and fixes the 2026-11-30 review's finding against this plan, which answered `FenceOwner` from the ledger without settling processes. The lock removes the race between a command admitted before a fence and executed after it.
  Date: 2026-12-01

- Decision: The local-host backend answers `Integrate` with `RefusedByMachine (OutsidePolicy IntegrationClass)`. Only the contained backend integrates.
  Rationale: The Integration Points list the local-host backend's operations without integration, and the real-use gate needs none. Exact-artifact integration is the supervised path's `planIntegration`, which the contained backend reaches through `Physical`.
  Date: 2026-12-01

- Decision: `Cleanup` removes the workspace's worktree (`git worktree remove --force`) and its host directories, and keeps the run branch in the machine's repository.
  Rationale: Commits made on a machine exist only there (cross-machine artifact transport is excluded), so deleting the branch would make the agent's committed work unreachable. The operator decides when to publish or delete it, as ADR 0125 already leaves to the local operator.
  Date: 2026-12-01


- Decision: Align with the Integration Points as revised later on 2026-12-01. The pack is `packs/machine-pack` and the host lives in its `machine-pack:daemon` sublibrary; the daemon executable lives in `packs/machine-distribution`. `Provision !BaseSelector` is resolved on the machine, which records the commit in the ledger and returns it with the instruction bundle, and later commands carry `base = Just commit`. A `FenceOwner` retry for the transfer that set the retained fence is answered from the ledger with the retained outcome. Resending happens only from `onSessionOpened`. File and process receipts take their attempt coordinates from the binding's `ToolDispatch` origin. One receipt's bounded content totals at most 1 MiB.
  Rationale: The contract wins on disagreement. Three of these changes adopt this plan's earlier requests (the instruction bundle, fence retries and the single resend owner), and the layout follows the `kernel-fitness` rules recorded in Surprises & Discoveries.
  Date: 2026-12-01

- Decision: `LaunchInput` carries only a requested run time and a requested output bound, both checked against the policy ceilings, and no program, argument, environment or directory. `ProcessOutput` carries the bounded stdout and stderr prefixes, which share the receipt content total. A `LaunchProcess` command stays in flight until its process settles, and its receipt is the settled view. The workspace lock is held only while launching.
  Rationale: The contract assigns both types to this plan. The rule that runs is fixed by the machine's approvals file, so the central side chooses only quantities that the ceilings already govern. Writing the receipt at settlement gives the offline-deadline case exactly one receipt to resend. Releasing the lock after launch lets `FenceOwner` take it and settle the cgroup.
  Date: 2026-12-01

- Decision: Milestone 1 is accepted by an in-process check, `MachinePack.HostSpec`, instead of the real daemon executable against a TLS fixture driver. The check drives the real `MachinePack.Handler`, `MachinePack.Host`, `MachinePack.Host.Local` and `MachinePack.Ledger` over a real Git repository, with a receipt sink that fails a case when a receipt reaches it before the ledger holds it. The restart case stops the host between retaining and sending through `HostEnv.afterRetained`, closes and reopens the ledger, and sees exactly one resend. The driver, the `SIGKILL` restart and the `Welcome`-fence-before-pool race are deferred; the EP-4 Milestone 3 real-use gate runs the daemon end to end first.
  Rationale: The user's standing priority is real use over qualification. The session transport is EP-1's and already has its own two-process check. The real-use gate exercises the daemon executable, its TLS session and its resend path on two real Macs, which is stronger evidence than a fixture driver.
  Date: 2026-12-01

- Decision: `MachineRefusal` gains `PathUnavailable` (`path-unavailable`): the path names no regular file in the workspace, names `.git`, or passes through a symbolic link. The central site turns it into a tool failure the model can act on. The MasterPlan's Decision Log records the contract change.
  Rationale: The protocol had no outcome for a missing file. An agent reads a missing path routinely, so every alternative was either a lie (an empty file) or a malformed command.
  Date: 2026-12-01

- Decision: A `GitCommit` that makes no commit is answered with `GitObserved`, the head and changed paths the machine sees. This covers a `HEAD` that is not the expected parent and not this operation's earlier commit on it, and a worktree with nothing to commit. The central site turns either into a tool failure: "call status again" or "nothing to commit".
  Rationale: The machine's observation is the honest answer, and it needs no new outcome constructor.
  Date: 2026-12-01

- Decision: The worktree key is the first 32 characters of the ledger's `workspaceKey`, a hex digest of the `WorkspaceRef`, not the reference's resource text. `openWorktreeAt` refuses any key that is not letters, digits and `-`.
  Rationale: The resource is chosen centrally, and it names a branch and a directory on the machine. A digest cannot carry `/`, `..` or an option.
  Date: 2026-12-01

- Decision: `openWorktreeAt`, `WorktreeAt`, `GitOptions` and `gitWith` live in `Shikigami.Workspace.Local.Worktree`, and `openRunWorktree`'s separate branch calls them. The rest of the steps are in `Shikigami.Workspace.Local.Steps`. The local-operator adapters now use `checkedPath`, `readWorktreeFile`, `replaceWorktreeFile` and `instructionFilesAt`, so their replacement is now synced and renamed. Their status, diff and commit bodies stay in the adapters, because those results are what the model sees and differ from the machine's receipts. The `local host` group and every other local test pass unchanged (46 cases).
  Rationale: `Steps` must import `RunWorktree`, so the worktree opening stays beside it to avoid an import cycle. Sharing the path check and the replacement keeps one implementation of the parts that guard the disk.
  Date: 2026-12-01

- Decision: The host's interface is narrower than the sketch. `HostEnv` reads the policy through `policy :: IO MachinePolicy` and gains `fatal` and `afterRetained`. `Backend` has no separate `recover`, because recovery calls `run`, and it takes the `AdmittedCommand` with no `HostedWorkspace`. `withHost` takes the ledger's in-progress envelopes and re-admits each under the current policy, counting it out of `inFlight`. A command refused on re-admission retains a refusal receipt. `setSender` installs the client's `sendReceipt` after the client exists. Until then a receipt is retained, not sent. The handler's `onFence` keeps applying ledger fences, so `applyLedgerFence` is not needed.
  Rationale: The admitted command is sealed (ADR 0081), so recovery cannot rebuild one without admission. Re-admission also applies a policy narrowed while the daemon was down. The client needs the host for `onSessionOpened`, and the host needs the client's sender, so one side is installed after the other.
  Date: 2026-12-01

- Decision: `Physical` exposes the physical steps at the granularity at which the stock adapters interleave them with store transactions and authorization, not the sketch's composites. `FileProvider` writes its prepared receipt, records the effect in the database, re-authorizes, replaces the file and then writes the applied receipt; `GitProvider` re-authorizes between capturing the tree and publishing the commit. A `replaceContained` or `gitCommit` composite would move those points and change the stock path's crash windows, so `Physical` exports the steps (`withContainedFile`, `replaceContainedFileOwned`, `readPrivateRecord`, `retainPrivateRecord`, `captureGitTree`, `storeTree`, `storeCommit`, `publishCommit`, `startCollector`, `startProcess`, `readCollectorReceipt`, `stopProcess`) and the callers keep their order. Composites the daemon needs belong to Milestone 3, with their own tests, because only the daemon has no transaction in between.
  Rationale: The milestone promises the stock path unchanged. The sketch said it fixes the shape (explicit inputs, no database), not every name.
  Date: 2026-12-02

- Decision: Private JSON records share one implementation. `Physical.readPrivateRecord` and `retainPrivateRecord` (with `RecordError`) read and atomically replace a bounded record in a workspace's metadata directory; `FileProvider`'s receipts (64 KiB) and the provisioning marker (4 KiB) use them. `inspectManagedIdentity` and `createManagedIdentity` moved into `Physical` and return `Either ProvisionError` instead of throwing; `Provision` turns a `Left` into the same abort as before. `reconcileCollector`, the one database-bound function in `Collector`, moved to `Supervisor`, which still exports it.
  Rationale: The daemon must handle a refusal as a value; the stock caller's behavior is unchanged.
  Date: 2026-12-02

- Decision: The Linux qualification build is repaired in this milestone rather than deferred. The frozen Nix cohort (360 to 384 packages) now includes the closure of the workspace fixture, the Kikan distribution's `exe:kikan-shikigami-workspace-supervisor` and the machine distribution's `exe:shikigami-machine`. `tools/qualification/export-cohort.py` records every local package inside the repository as `{"type":"local","path":...}`, so the eight packs (`packs/kikan-shikigami-binding`, `packs/kikan-shikigami`, `packs/machine-pack`, `packs/machine-distribution` and the four flow packs) are staged from the source tree like the application packages; `flake.module.nix` admits those pack directories into the build source. `nix/qualification-package.nix` mirrors `cabal.project`'s `kioku-core` `allow-newer`, and its dependency build targets every local package, because cabal refuses `--only-dependencies` when a target depends on a local package that is not one (Cabal-7072). `tests/workspace/run-linux.sh` starts `kikan-shikigami-workspace-supervisor`: since the authority moved into `packs/kikan-shikigami-binding` on 2026-11-16, the stock `shikigami-workspace-supervisor` composes no authority and refuses every launch. `tests/workspace/prototype/Adaptive.hs` passes the evidence host `AgentRunDeps` gained. The fixture's template agent, `agents/triage-note.dhall`, declares a Kikan `kizashi.signal` output and imports the binding's `dhall/Outputs.dhall`: `run-apple.sh` copies that file into the guest, and `Durable.hs`, `Continuing.hs` and `Adaptive.hs` clear the template's outputs, because the workspace cases test no output and the fixture composes no output registry. The Interfaces section said `nix/qualification-package.nix` is not changed; that was about Milestone 3's daemon output. The `shikigami-machine` root added here is what Milestone 3's `packages.aarch64-linux.shikigami-machine` needs from the cohort.
  Rationale: Milestone 2's acceptance is the three `run-apple.sh` modes, and none could build or launch (FRIC-141, FRIC-138).
  Date: 2026-12-02

- Decision: The contained backend's process image comes from the daemon's settings, and an approved rule becomes a `ProcessCommand` by a fixed translation. The plan said `LaunchProcess` builds its record through `processPolicyCommand`, but admission hands the host an approvals-file `ApprovedRule` (a host program path, arguments, inherited variable names, a deadline and an output limit), and the machine policy's `SystemdProcess` section holds only the properties digest and the identity range. `ContainedSettings` therefore carries the stock `ProcessImage` (image root, image digest, and the environment, deadline and collector helpers), installed with the daemon. A rule's program must lie under the image root, and its executable is that path relative to the root, which is where the contained process sees it. A program outside the root is refused as `OutsidePolicy ProcessClass`. The arguments are the rule's own. The working directory is the workspace root. The environment is the rule's `inherit` names, read from the daemon's environment at launch. The timeout and output bound are the admitted `LaunchInput`. The profile coordinate is `systemdProfileIdentity` of the resulting `SystemdProfile`.
  Rationale: Approvals are resolved on the machine's own filesystem at load (`resolveProgram`), so naming the program by its host path under the image keeps that check meaningful, and the image is a runtime artifact of the daemon's installation, not a central or policy fact.
  Date: 2026-12-02

- Decision: Milestone 3's Linux qualification follows Milestone 1's accepted precedent.
  - The `machine` arm of the workspace fixture, `tests/workspace/prototype/Machine.hs`, drives the daemon's real handler, host, ledger and contained backend in one process as root in the guest. It does not start the daemon executable against the fixture driver.
  - So `run-apple.sh --machine` copies no daemon closure, and the fixture depends on `machine-pack:daemon` and `machine-pack:protocol` instead of the `test-support` sublibrary, which does not exist.
  - The `run-linux.sh --machine` mode reuses the stock image and native payload. The arm writes its own `SystemdProcess` approvals with the guest's compiled properties identity and identity range 61000 to 61099.
  - The `NoProcessTools` file is not written. The arm instead proves that a policy whose properties differ is refused.
  - `packages.shikigami-machine` builds the daemon from the frozen lock through `nix/qualification-package.nix`'s `machineDaemon` mode, which reuses the fixture's dependency cache.

  Rationale: The user's standing priority is real use over qualification. The driver and the executable-level restart were deferred in Milestone 1 for the same reason. An in-process arm qualifies what Milestone 3 adds, which is containment, local deadlines and whole-cgroup cancellation. Starting the executable adds only the session transport, which EP-1 and the real-use gate already exercise.
  Date: 2026-12-02

- Decision: `Integrate` is deferred from Milestone 3. Both backends answer it with `RefusedByMachine (OutsidePolicy IntegrationClass)`, a refusal the central side already handles before anything is reserved.
  - The stock planner, `Shikigami.Workspace.Integration.planIntegration`, takes `WorkspaceBinding`s and `GitRecord`s from the database.
  - On a machine, each named workspace's committed candidate would come from the ledger's `GitCommitted` receipts. That needs an explicit-input planner, like the Milestone 2 split, and a rule for which candidate a workspace contributes.
  - Integration returns as its own follow-up when plan 122 places a multi-workspace assignment on one machine. Until then plan 122 must expect the refusal.

  Rationale: The real-use gate and the routine agents use only edits, Git and validation commands. The user's standing priority is the thinnest working path. A refusal is safe because `Integrate` reserves nothing on refusal.
  Date: 2026-12-02

- Decision: A contained process's environment comes from the image, never from the daemon's own environment.
  - A rule's `inherit` chooses among `PATH=/bin`, `HOME=/scratch`, `TMPDIR=/scratch`, `LANG=C.UTF-8` and `LC_ALL=C.UTF-8`, which `MachinePack.Host.Contained.containedEnvironment` defines. Any other name refuses the launch.
  - Previously, `ruleCommand` copied the named variables from the root daemon's environment. Those values described the host, not the image, so `PATH` named host directories that do not exist inside the `RootDirectory`. It was also a path for host state into the process.

  Rationale: The image is the whole world a contained process sees. Its environment should describe that world.
  Date: 2026-12-02

- Decision: An operator gets three pieces for a real contained machine.
  - **`shikigami-machine containment`** (exit 14 when a check fails) prints the compiled properties identity that a `SystemdProcess` section must name, and checks Linux, root, systemd and cgroup v2. `run` now exits 14 for the same failures, not 2. The approvals-file refusal (2) stays separate from a machine that cannot contain processes.
  - **`packages.<system>.shikigami-machine`** now also carries the collector and the deadline guard.
  - **`legacyPackages.<system>.shikigamiProcessImage { tools }`** (`nix/machine-image.nix`) builds an immutable root. It holds the tools' closure, busybox `env` and `sh`, the guard, and an `image.json` that is the daemon's `processImage` setting.
  - `docs/operations/machines.md` section 6 walks through all of this.

  Rationale: Without them, using the contained backend for real meant copying the fixture's shell. The order the user chose on 2026-12-02 puts real use first.
  Date: 2026-12-02

- Decision: Milestone 4's restart clauses are accepted in process, following the Milestone 1 and 3 precedent.
  - **A daemon stopped under a running launch.** The `--machine` arm stops the daemon's handler, host and ledger and starts them again in the same guest. No `SIGKILL` is sent to an executable. The cases cover a launch whose deadline passes while no daemon runs, and a launch resumed and settled without a second launch, counted by the payload's launch counter.
  - **A daemon stopped between ledger write and send.** `HostSpec`'s "a receipt retained and not sent is sent once when the next session opens" covers it.
  - **A reboot.** A launch with no unit and no collector evidence is decided by `abandonedLaunch`, which `ContainedSpec` covers. The guest is not rebooted.

  Rationale: The ledger, the launch records and the collector's evidence are files, and a resumed daemon reads only them. An in-process stop drops every thread and the ledger lock, as a kill does, and shares no state with the next start. A kill of the executable adds only the session transport, which EP-1 and the real-use rehearsals exercise. Rebooting a guest mid-run is not available in the fixture. The user's standing priority is real use over qualification.
  Date: 2026-12-03

## Outcomes & Retrospective

Plan 121 is complete (2026-12-03). An enrolled machine now hosts workspace operations itself.
- **The local-host backend.** On macOS or Linux it provisions a checkout, reads, edits, runs Git status, diff and commit, fences, and cleans up. It has carried a real local-operator run from the Mac since 2026-12-01.
- **The contained backend.** On a Linux machine with a `SystemdProcess` section it does the same work in a private copy owned by a reserved account. It also runs approved command rules under systemd in an immutable image, with an absolute local deadline, whole-cgroup cancellation and bounded output. A receipt is retained in the ledger before it is sent, and a restarted daemon resumes a running launch instead of starting it again.
- **`Shikigami.Workspace.Physical`.** This is the one seam both the stock supervisor and the daemon use for the supervised physical steps.

Acceptance evidence, on the runtime built at `50ff26f6` in disposable Apple containers:

```text
PASS the contained backend starts as root with systemd, cgroup v2 and the policy's properties, and refuses other properties
PASS contained provisioning resolves the base and hands the private copy to a reserved account
PASS a contained edit, a supervised validation with bounded output and a Git commit settle in order
PASS a held contained command is observed running, and cancellation settles it and its launch
PASS a launch past its local deadline settles as timed out
PASS a launch whose deadline passes while the daemon is stopped settles as timed out at the next start
PASS a daemon restarted under a running command resumes its wait, never relaunches it, and retains its settled receipt
PASS cleanup settles the workspace and removes its private copy
Contained machine backend passed (8 cases).
```

The existing matrices passed unchanged on that runtime: `--prototype` 10 cases, `--git` 13, `--workspace-gates` 22. The machine-pack suite passes 127 cases.

Real use found what the suites did not. The Linux rehearsal of `workspace.exec` found five contained-backend defects, and the qualification found three more (Surprises & Discoveries). Every one passed the macOS suite, because the contained paths run only on Linux as root. Running the actual daemon against a real machine early, before the qualification, made those failures cheap to locate. The fixture's own silence was the costliest part. Making a failure name its cause turned each diagnosis from a rebuild cycle into a single run.

Left for later, by decision:
- `Integrate` is refused by both backends until plan 122 places a multi-workspace assignment on one machine.
- The executable-level `SIGKILL` and guest-reboot cases are accepted in process.

Friction recorded under this plan:
- **FRIC-141, resolved.** The frozen cohort now carries the Kikan binding, and every mode builds.
- **FRIC-142, accepted earlier.** The remote builder's disk filled.
- **FRIC-143, accepted.** En's 1 ms limit for checking a proof's restrictions intermittently rejects one gate case in a translated guest; rerun such a run. The fix belongs to En. Plan 122's `--machine-relay` mode will be exposed to it.
- **FRIC-144, resolved.** The Linux fixture now names its failures.


## Context and Orientation

Shikigami is a Cabal multi-package Haskell service. `shikigami-core` owns the domain types and the PostgreSQL stores; `shikigami-workers` owns long-running processes and the supervised Linux workspace adapters. The kernel boundary ([ADR 0129](../adr/0129-the-kernel-owns-primitives-and-use-cases-ship-as-declarations-or-packs.md)) closes the list of top-level namespaces under `shikigami-core/src/Shikigami/` and `just kernel-fitness` fails on a new one; use cases ship as *packs*, packages under `packs/`. [ADR 0135](../adr/0135-machine-daemons-ship-as-a-pack-behind-a-kernel-workspace-site-port.md) puts everything that knows what a machine is in the pack package `packs/machine-pack` (Cabal package `machine-pack`, module root `MachinePack`), and gives the kernel only a *workspace site* port, owned by EP-4. A pack's main library may depend only on `shikigami-core:flow-sdk` and `shikigami-core:pack-sdk`, so the pack has three named sublibraries: `machine-pack:protocol` (`MachinePack.Types`, `MachinePack.Protocol`, `MachinePack.Bounds`, under the same SDK-only rule), `machine-pack:gateway` (`MachinePack.Gateway`, `MachinePack.Relay`) and `machine-pack:daemon` (`MachinePack.Client`, `MachinePack.Policy`, `MachinePack.Ledger`, `MachinePack.Host` and EP-1's `MachinePack.Identity`). The `daemon` sublibrary may depend on `shikigami-core`, `shikigami-core:local-host` and, from this plan's contained-backend milestone onward, `shikigami-workers:physical`. The main library never depends on `gateway` or `daemon`. The executables, including the daemon `shikigami-machine`, live in the library-less distribution package `packs/machine-distribution`. Paths below write the `daemon` sublibrary's source directory as `packs/machine-pack/daemon/`; use the directory EP-1 created.

A *machine* is a computer enrolled by EP-1 ([plan 119](119-enroll-machines-and-hold-outbound-daemon-sessions-with-revocable-identities.md)). Its daemon connects outbound to the central gateway and exchanges *frames*, JSON messages of the closed sum `MachineFrame` in `MachinePack.Protocol`: `Hello`, `Challenge`, `Proof`, `Welcome`, `SessionRefused`, `Heartbeat`, `Command`, `Receipt`, `Ack`, `Fence` and `FenceApplied`. A `Command` frame carries a `CommandEnvelope {commandId, binding, operation, deadline, issuedAt}`. Its `CommandBinding` names the machine, the `WorkspaceRef`, the binding digest, the repository, the base (`base :: Maybe (WorkspaceCoordinate "git-object")`, `Nothing` only on `Provision` and the provisioned commit on every later command), the assignment, the agent `principal :: AgentName`, the resolved `owner`, the owner `epoch :: StateRevision "worker-owner"`, and `origin :: CommandOrigin`. `CommandOrigin` is closed: `ToolDispatch {operationId, attemptId, claimOwner, generation}` for a command issued by a dispatched tool, and `SiteControl {operationId}` for provisioning, fencing, write admission and cleanup issued by the central workspace host, which have no dispatch context. Its `MachineOperation` is one of `Provision !BaseSelector`, `ReadFile`, `ListFiles`, `ReplaceFile !Replacement`, `LaunchProcess !RuleName !LaunchInput`, `ObserveProcess`, `CancelProcess`, `GitStatus`, `GitDiff`, `GitCommit`, `Integrate !(NonEmpty WorkspaceRef)`, `FenceOwner !TransferIntent`, `AdmitWrite` and `Cleanup`. A `BaseSelector` is the text of the approvals entry's `base`, a commit or a reference; the central host holds none of a machine-site repository's objects, so the machine resolves it. `RuleName` is the approvals file's rule name. This plan defines `LaunchInput` and `ProcessOutput` (Milestone 3). A `Receipt` frame carries `ReceiptEnvelope {commandId, binding, outcome}`, whose `MachineOutcome` is one of `Provisioned`, `FileRead`, `FilesListed`, `FileReplaced !FileReceipt`, `ProcessObserved !ProcessView !ProcessOutput`, `GitObserved`, `GitCommitted`, `Integrated`, `Fenced !FenceOutcome`, `WriteAdmitted`, `CleanedUp`, `RefusedByMachine !MachineRefusal` and `Unresolved`. `Provisioned` carries the resolved commit and the workspace's instruction bundle. The other payload fields are EP-1's; this plan fills them and adds no constructor. An *acknowledgement* is the gateway's `Ack` frame for one command id. The session client exposes `sendReceipt :: ReceiptEnvelope -> IO ()` (receipts queue until a session exists) and calls a `MachineSessionHandler {onSessionOpened :: MachineSessionId -> IO (), onCommand, onFence, onAck}` whose callbacks must record and enqueue, never execute. `onSessionOpened` runs after the `Welcome` fences are applied; this plan is the only owner of resending and resends from it. `MachinePack.Bounds` (EP-1) defines the four bounds every child uses: frames before authentication at most 16 KiB; frames after authentication at most 2 MiB, checked before parsing; the bounded content of one receipt (read bytes, diff bytes, stdout and stderr prefixes) at most 1 MiB of raw bytes in total, carried base64-encoded; and a ledger record at most 2 MiB.

The *local policy* is the machine's local-operator approvals file, `schema/LocalOperator.dhall`, loaded by `Shikigami.Trust.LocalOperator.Approvals` ([ADR 0136](../adr/0136-a-machine-local-policy-is-the-local-operator-approvals-file.md)). Its `repositories` entries (`LocalRepository`, read through `identity`, `source`, `base` and `placement`) name the repositories the machine hosts; `source` is the machine's own checkout, whose Git object store the daemon provisions from. Its agent approvals name, per agent and repository, the capabilities and command rules. EP-2 ([plan 120](120-enforce-local-machine-policy-over-typed-bound-commands-with-a-retained-ledger.md)) adds an optional `machine` section with the containment (`NoProcessTools`, or `SystemdProcess` with a properties identity and a uid range `identities {first, count}`) and ceilings (`concurrentCommands`, `processSeconds`, `outputBytes`, `diskBytes`), builds `MachinePolicy` in `MachinePack.Policy`, and defines the pure admission function `admitCommand :: MachinePolicy -> AdmissionState -> UTCTime -> CommandEnvelope -> Either MachineRefusal AdmittedCommand`, where `AdmissionState {machine, fences, inFlight, provisioned :: Map WorkspaceRef (WorkspaceCoordinate "git-object")}`. `inFlight` counts every admitted command whose receipt is not yet written. Admission refuses with `UnknownRepository` a `Provision` whose selector is neither the approvals entry's `base` text nor an exact commit (an exact commit is the explicit base of a partition successor, which the host checks further), and any other command whose workspace is not in `provisioned` or whose base differs from the recorded commit (including every workspace an `Integrate` names). It refuses a command whose epoch is below the workspace fence with `StaleEpoch`, except a `FenceOwner` whose transfer operation id equals the one that set the retained fence; that retry is admitted and this plan answers it from the ledger. `AdmittedCommand` is sealed ([ADR 0081](../adr/0081-validated-results-use-private-seals-and-public-read-views.md)): only `admitCommand` makes one, and this plan reads it through its public read views: `envelope`, `operationClass`, `repository :: HostedRepository` (`{identity, source, base, placement}`, built by `MachinePack.Policy` from the approvals entry), `rule :: Maybe ApprovedRule`, `retriedFence :: Bool` and `admittedAt`. Admission's ceiling check (check 10) compares `inFlight` with `concurrentCommands` and, for `LaunchProcess`, requires `LaunchInput.seconds` to be at most the smaller of the rule's deadline and `processSeconds`, and `LaunchInput.outputBytes` at most the smaller of the rule's output limit and `outputBytes`. EP-1 owns `MachinePack.Identity` (private key, machine id, gateway pin). EP-2 owns `MachinePack.Ledger`: fsynced, atomically renamed files under the daemon state directory retaining, per workspace, the greatest applied `fencedBelow` and the provisioned commit, and per command id the admitted envelope, the receipt and the acknowledgement marker. The ledger only retains receipts and answers duplicate commands; it does not resend; `recoverLedger` refuses to start on a corrupt record. Plan 120's ledger operations are `openLedger`, `recoverLedger`, `lookupCommand`, `recordAdmitted`, `recordReceipt` (which, for a `Provisioned` outcome, first records the workspace's provisioned commit and then the receipt), `recordAck`, `applyFence :: Ledger -> Maybe MachineCommandId -> FenceEnvelope -> IO (Either LedgerError ())` (the command id is the `FenceOwner` whose receipt holds the outcome, `Nothing` for a `Welcome` or `Fence` frame), `fenceOutcomeCommand :: Ledger -> WorkspaceRef -> IO (Maybe MachineCommandId)`, `admissionState :: Ledger -> MachineId -> IO AdmissionState` and `unacknowledgedReceipts`. The fence view inside `AdmissionState` is read with `appliedFence :: WorkspaceRef -> FenceView -> Maybe AppliedFence`, where `AppliedFence {fencedBelow, transfer}`. Plan 120's handler (`MachinePack.Handler`, `HandlerEnv`) admits each command, calls `recordAdmitted`, and puts a freshly admitted command on `HandlerEnv.admitted :: TBQueue AdmittedCommand`, which this plan's pool consumes.

A *fence* is the proof that an earlier owner of a workspace can no longer write. The transfer vocabulary is `Shikigami.WorkerSession.Transfer` in `shikigami-core/src/Shikigami/WorkerSession/Transfer.hs`: `TransferIntent` (fields include `operationId`, `oldEpoch`, `newEpoch` and `workspace`), `FenceProof {format, workspace, operationId, fingerprint, oldEpoch, newEpoch, receipt}`, `FenceOutcome = FencedAndSettled !FenceProof | FenceUnresolved | FenceConflict | FenceUnavailable` (EP-4 adds `SupersededAcrossPartition`, which this plan never produces), `transferFingerprint` and `matchesFence`. The supervisor builds its proof in `retainFenceTx` (`shikigami-core/src/Shikigami/Workspace/TransferStore.hs`) as `FenceProof V1 workspace intent.operationId (transferFingerprint intent) intent.oldEpoch intent.newEpoch (providerReceiptFor "shikigami.workspace-fence/1" …)`, with `providerReceiptFor` from `Shikigami.WorkerSession.Input`. On a machine the retained value is `fencedBelow`, the successor's epoch (`intent.newEpoch`); a command whose epoch is below it is refused with `StaleEpoch` ([ADR 0063](../adr/0063-handoffs-establish-epochs-only-after-fences-and-versioned-owner-receipts.md)).

The **local-host sublibrary** is `shikigami-core:local-host` (`shikigami-core/local-host/`). `Shikigami.Workspace.Local.Worktree` exports `RunWorktree {repository, source, root, branch, base, placement, suffix}`, `WorktreeError`, `openRunWorktree :: FilePath -> AgentName -> WorkflowId -> LocalRepository -> IO (Either WorktreeError RunWorktree)`, `releaseRunWorktree` and `gitIn :: FilePath -> [Text] -> IO (Either Text Text)` (runs `git -C dir args`). Under `SeparateWorktree` it creates `stateDirectory/worktrees/<repository>/<suffix>` with `git worktree add --quiet -b shikigami/<agent>/<suffix> <root> <commit>` and reopens an existing one only if it is on the same branch, never resetting it. `Shikigami.Workspace.Local.Adapters` exports the `workspace.edit`, `workspace.exec` and `workspace.git` tools at revision `local-1` and `localWorkspaceHost`, which freezes the `AGENTS.md` instruction files at the base with `mkInstructionBundle 65536` (`Shikigami.Workspace.Instructions`). Its private `withPath` refuses a path that is not a valid relative workspace path, names `.git`, or passes through a symbolic link. The behavior of these modules is covered by the `local host` group of `shikigami-core/test/Shikigami/LocalHostSpec.hs`, which must keep passing unchanged.

The **supervised Linux path** is in `shikigami-workers/src/Shikigami/Workspace/`. A *containment profile* is the set of systemd unit properties a validation command runs under (immutable `RootDirectory`, private network and PID namespace, empty capability bounding set, syscall filter, bounded `RuntimeMaxSec`). `Systemd` renders them (`systemdProperties`, `systemdProfileIdentity`, `systemdPropertiesIdentity`), starts the command and its collector (`startProcess`, `startCollector`), observes (`collectorActive`), stops (`stopProcess`), reads the boot identity (`systemdBootIdentity`) and builds the command line (`processArguments`), which puts the `shikigami-workspace-deadline` guard (`shikigami-workers/cbits/workspace-deadline.c`, packaged by `nix/workspace-deadline.nix`) in front of the command with the record's absolute deadline. A *cgroup* is the kernel control group holding a unit's process and every descendant; a command is settled only when the whole cgroup is empty. The *collector* is the `shikigami-workspace-collector` executable (`shikigami-workers/app/workspace-collector/Main.hs`, C in `shikigami-workers/cbits/workspace-collector.c`) that drains output into bounded private files and writes a fact that `Collector` reads (`readCollectorReceipt`, `readCollectorIdentity`, `collectorFailed`). `ContainedFile` (C in `shikigami-workers/cbits/workspace-files.c`) provides `withContainedFile`, `withWorkspaceLock`, `readContainedFile`, `listContainedFiles`, `replaceContainedFileOwned`, `provisionContainedRoot` and `checkPrivateDirectory`. `GitObjects` (`storeBlob`, `storeTree`, `storeCommit`, `publishCommit`, `verifyPublishedCommit`, `changedPaths`, `objectDiff`, `readHead`, `readCommit`, `readFlatTree`, `readBlob`), `GitCapture.captureGitTree` and `Git.runWorkspaceGit` handle Git. `Allocation` names a workspace's directories (`workspaceFiles`, `workspaceMetadata`, `workspaceScratch`). `Integration.planIntegration` combines exact worker commits. The store-coupled callers are `Supervisor` (`superviseProcess`, `reconcileProcess`, `lockedProcess`, `observe`, `stopControlled`, `publishProcessReceipt`, and the `SupervisorBackend` record `{bootIdentity, capture, launch, collectorActive, stop}` built by `systemdSupervisorBackend`), `FileProvider` (`fileAdapter`, `readFileFor`, `replaceFileFor`, `readPrivateReceipt`, `writePrivateReceipt`, `reconcileFileEffect`, `publishFileReceipt`), `GitProvider` (`gitAdapterFor`, `runGitToolFor`, `GitBackend`, `nativeGitBackend`, `publishGitReceipt`), `Provision` (`provisionWorkspaceProfile`, `provisionRoots`, `nativeProvisionBackend`), `Cleanup.cleanupWorkspace` and `Transfer.workspaceTransferProvider`. Which of these import a database is recorded in Surprises & Discoveries.

The receipt payloads are existing core types: `Replacement {path, expected, content}` and `FileReceipt {operationId, attemptId, generation, fingerprint, bindingDigest, instructionDigest, path, target, expected, result, state}` with `ReceiptState = EditPrepared | EditApplied | EditRefused` and `contentDigest` (label `shikigami.workspace-content/1`) in `shikigami-core/src/Shikigami/Workspace/Provider.hs`; `ProcessRecord`, `ProcessReceipt`, `ProcessPhase` (`ProcessReserved | ProcessLaunchRequested | ProcessRunning | ProcessSettled | ProcessRefused | ProcessUnresolved`), `ProcessTermination` (`ProcessExited | ProcessTimedOut | ProcessCancelled`) and `processUnit` in `shikigami-core/src/Shikigami/Workspace/Process.hs`; `ProcessView` and `validView` (which caps stdout plus stderr at 1 MiB) in `shikigami-core/src/Shikigami/Workspace/Protocol.hs`; `GitRecord` and `GitCandidate` in `shikigami-core/src/Shikigami/Workspace/GitTypes.hs`. A prepared file receipt is intent, not proof; only an applied receipt proves publication ([ADR 0060](../adr/0060-safe-recovery-spends-new-attempts-and-retains-independent-receipts.md)).

Value and style rules: [ADR 0080](../adr/0080-opaque-checked-values-do-not-expose-generic-construction.md) (private constructors and checked parsers), [ADR 0081](../adr/0081-validated-results-use-private-seals-and-public-read-views.md), [ADR 0085](../adr/0085-attempt-fencing-retains-its-owner-token-and-generation-scope.md) (`ClaimOwner` and the attempt generation travel unchanged into every receipt), [ADR 0091](../adr/0091-operation-uncertainty-and-call-ordinals-retain-their-meanings.md) (closed sums, not booleans), [ADR 0101](../adr/0101-process-intent-decoding-preserves-launch-and-receipt-uncertainty.md) (a corrupt retained record is a refusal, never absence or permission to launch again) and [ADR 0102](../adr/0102-workspaces-have-allocated-identities-beside-stable-origin-locators.md) (the workspace identity is allocated centrally; the machine allocates none). Records use unprefixed strict fields under `DuplicateRecordFields` and `NoFieldSelectors` ([the record patterns](mori://shinzui/haskell-jitsurei/docs/core-record-patterns)); modules follow [the vertical-slice guide](mori://shinzui/keiro-runtime-patterns/docs/architecture-vertical-slice-modules) and [the domain scalar standard](mori://shinzui/keiro-runtime-patterns/docs/architecture-domain-newtypes-and-typeids). The containment backend is `mori://systemd/systemd` (project-relative `man/systemd.exec.xml`, `man/systemd.service.xml`, `man/systemd.kill.xml`; artifact-level URIs pending), as [plan 96](96-provide-governed-mutable-repository-workspaces-for-durable-agents.md) recorded. No workflow body changes in this plan, so [docs/workflow-versioning.md](../workflow-versioning.md) needs no patch; `just keiro-gate` confirms it.

Qualification environment. `AGENTS.md` names Apple containers as the preferred Linux environment. `tests/workspace/run-apple.sh MODE` accepts today `--prototype`, `--provision`, `--git`, `--workflow`, `--workflow-only`, `--workspace-gates`, `--qualify`, `--continuing-only`, `--handoff-only`, `--ownership-only`, `--adaptive-only`, `--adaptive-transfer-only` and `--adaptive-live-only`. It builds the fixture runtime through `nix/qualification-package.nix` (whose `prototypeExecutables` today lists `shikigami`, `shikigami-migrate`, `shikigami-workspace-collector` and `shikigami-workspace-supervisor`, plus the fixture's `shikigami-workspace-prototype`), starts one disposable arm64 guest, copies the runtime and fixture sources in, and runs `tests/workspace/run-linux.sh MODE RUNTIME`, which refuses any host that is not a marked disposable root guest with systemd and cgroup v2. The `--prototype`, `--git` and `--workspace-gates` modes print `Workspace Linux prototype passed (10 cases)`, `Workspace Linux process and local Git prototype passed (13 cases)` and `Workspace-owned native gates passed (22 cases)`. The fixture executable is `tests/workspace/prototype/Main.hs` with modules registered in `tests/workspace/prototype/workspace-linux-fixture.cabal`; `tests/workspace/prototype-payload.c` is a payload whose descendant calls `setsid` and ignores `SIGTERM`. If the Nix build stalls at two cores, use the configured remote builder for the Haskell build and keep the Apple guest for runtime qualification (FRIC-21). Apple container 1.5.0 steps the guest clock every thirty seconds (FRIC-24); the deadline guard correctly expires under that step, and fixtures keep clock-change protection on. The optional amd64 guest fails its first isolated payload under translation (FRIC-22), so arm64 is the required architecture.


## Plan of Work

### Milestone 1: the local-host backend

This milestone needs EP-2 Complete, which supplies `AdmittedCommand`, `MachinePolicy` and `MachinePack.Ledger`, and through it EP-1's protocol, client and daemon executable. It is what EP-4 milestone 3, the real-use gate, waits for. At its end a daemon on any platform executes admitted edit and Git commands in worktrees made from the approved repository's object store, and the whole proof runs on one Mac.

First add an authority-free step module to the local-host sublibrary, `shikigami-core/local-host/Shikigami/Workspace/Local/Steps.hs` (new), and list it in the `library local-host` stanza of `shikigami-core/shikigami-core.cabal`. It holds the IO that `Adapters` performs today, parameterized by limits and with no `Authority`, `ActionRecord` or JSON input:

```haskell
-- | The Git options every daemon invocation adds; the local-operator tools pass [].
newtype GitOptions = GitOptions [Text]

-- | Open or reopen a separate worktree on a run branch at an exact commit,
-- keyed by @key@. Never in place; never resets an existing branch.
data WorktreeAt = WorktreeAt
  { stateDirectory :: !FilePath,
    agent :: !AgentName,
    key :: !Text,
    repository :: !RepositoryId,
    source :: !FilePath,
    base :: !Text,          -- a commit or a reference, resolved with rev-parse
    git :: !GitOptions
  }

openWorktreeAt :: WorktreeAt -> IO (Either WorktreeError RunWorktree)

-- | Whether @commit@ is in the source's object store and is @selector@'s commit
-- or one of its ancestors (git merge-base --is-ancestor).
reachableFrom :: GitOptions -> FilePath -> Text -> Text -> IO (Either StepError Bool)

checkedPath :: FilePath -> Text -> IO (Either PathRefusal FilePath)
readWorktreeFile :: FilePath -> Int -> FilePath -> IO (Either StepError (ByteString, Truncation))
listWorktreeFiles :: GitOptions -> FilePath -> Int -> IO (Either StepError [Text])
replaceWorktreeFile :: FilePath -> FilePath -> Maybe (WorkspaceCoordinate "content-digest") -> Text -> IO (Either StepError ReplaceResult)
worktreeStatus :: GitOptions -> FilePath -> IO (Either StepError StatusView)
worktreeDiff :: GitOptions -> FilePath -> Int -> IO (Either StepError (Text, Truncation))
commitWorktree :: GitOptions -> FilePath -> CommitRequest -> IO (Either StepError CommitResult)
removeWorktree :: GitOptions -> RunWorktree -> IO (Either StepError ())
```

`openWorktreeAt` is the `SeparateWorktree` branch of `openRunWorktree` with the key and the commit as arguments; `openRunWorktree` becomes `openWorktreeAt WorktreeAt {stateDirectory = dir, agent, key = runId.unWorkflowId, repository = repository.identity, source = repository.source, base = repository.base, git = GitOptions []}` for `SeparateWorktree` and keeps its `InPlace` branch, so local-operator runs behave exactly as before. `checkedPath` is the existing `withPath` check. `replaceWorktreeFile` compares the current bytes with the wanted bytes (equal means applied without a write), refuses when the current `contentDigest` differs from `expected`, and otherwise writes a temporary file, fsyncs it, renames it over the target and fsyncs the directory. `commitWorktree` checks that `HEAD` equals the expected parent, runs `git add -A` and `git commit --no-verify --quiet` with the message and trailers the request carries, and returns the commit, its tree (`git rev-parse <commit>^{tree}`) and the changed paths (`git diff --name-only <parent> <commit>`). When `HEAD` is not the expected parent but `HEAD`'s parent is, and `HEAD`'s message carries the same `Shikigami-Operation` trailer, it returns that commit instead of refusing, so a new attempt of an uncertain commit converges on the commit the earlier attempt made. Refactor `Adapters.editTool` and `gitTool` to call these steps with their current 256 KiB and 32 KiB limits, their current digest label and `GitOptions []`, keeping their authority calls and record entries where they are. The `local host` test group passes unchanged.

Then create the host in the pack's `daemon` sublibrary, `packs/machine-pack/daemon/MachinePack/Host.hs` (new). The sublibrary already depends on `shikigami-core` and `shikigami-core:local-host`:

```haskell
data HostEnv = HostEnv
  { machine :: !MachineId,
    policy :: !MachinePolicy,
    ledger :: !Ledger,
    backend :: !Backend,
    stateDirectory :: !FilePath,
    clock :: !(IO UTCTime),
    emit :: !(HostEvent -> IO ())
  }

-- | One admitted command to its outcome. Total: an IO exception or a missing
-- fact becomes 'Unresolved', never a fabricated success.
executeAdmitted :: HostEnv -> AdmittedCommand -> IO MachineOutcome

data Host -- opaque: the env, the pool, the workspace locks and the sender

-- | Start the bounded pool (size = ceilings.concurrentCommands), recover the
-- admitted commands that have no receipt, run the action, then drain.
withHost :: HostEnv -> (ReceiptEnvelope -> IO ()) -> (Host -> IO a) -> IO a

-- | The pool consumes plan 120's HandlerEnv.admitted queue; onCommand only enqueues.
consume :: Host -> TBQueue AdmittedCommand -> IO ()

-- | Send every retained receipt without an acknowledgement, oldest first.
-- The daemon's onSessionOpened calls it; nothing else resends.
resendUnacknowledged :: Host -> MachineSessionId -> IO ResendSummary

-- | Apply a Welcome or Fence frame's fence to the ledger before returning.
applyLedgerFence :: Host -> FenceEnvelope -> IO (Either LedgerError ())

data Backend = Backend
  { containment :: !ContainmentProfile,
    run :: !(HostedWorkspace -> AdmittedCommand -> IO MachineOutcome),
    settle :: !(HostedWorkspace -> IO (Either HostFailure ())),
    recover :: !(HostedWorkspace -> AdmittedCommand -> IO MachineOutcome)
  }

data ResendSummary = ResendSummary {resent :: !Natural, oldest :: !(Maybe UTCTime)}
```

`HostedWorkspace` is the host's handle for one `WorkspaceRef`: the per-workspace lock and the directories derived from the state directory and the reference's resource coordinate. The machine never receives a path from the central runtime. A pool worker takes an admitted command from `HandlerEnv.admitted`, takes its workspace lock, re-reads the workspace fence (`appliedFence` over `admissionState`) and answers `RefusedByMachine StaleEpoch` if the binding's epoch is now below it, answers `RefusedByMachine DeadlinePassed` if the envelope deadline has passed, and otherwise calls `executeAdmitted`. It then builds the `ReceiptEnvelope` with the original binding, writes it with `recordReceipt`, emits `machine.host.receipt_retained`, and only then calls the sender and emits `machine.host.receipt_sent`. A failed ledger write leaves the command admitted without a receipt and emits `machine.host.ledger_failed`; the command is retried at the next start, and nothing is sent. Admission already refuses a command when `inFlight` reaches `ceilings.concurrentCommands` (`CeilingExceeded ConcurrentCommands`), so the queue never holds more than the ceiling.

`executeAdmitted` dispatches on the operation. `FenceOwner intent` first checks the read view `retriedFence`: when it is true (the retained fence's `transfer` equals `intent.operationId`), the host reads `fenceOutcomeCommand` for the workspace, looks up that command's receipt with `lookupCommand`, and answers its `Fenced` outcome unchanged, without settling or writing a fence. Otherwise it checks that `intent.workspace` is the binding's workspace, `intent.oldEpoch` is the binding's epoch and `intent.newEpoch` is greater, else answers `RefusedByMachine MalformedCommand`; calls the backend's `settle`; applies the fence with `applyFence ledger (Just commandId) FenceEnvelope {workspace = intent.workspace, fencedBelow = intent.newEpoch, transfer = intent.operationId}`, so a retry can find this command's receipt; and answers `Fenced (FencedAndSettled proof)` with `proof = FenceProof V1 intent.workspace intent.operationId (transferFingerprint intent) intent.oldEpoch intent.newEpoch (providerReceiptFor "shikigami.machine-fence/1" (toJSON (bindingDigest, intent)))`, which `matchesFence intent` accepts. If `settle` fails it answers `Fenced FenceUnresolved` and writes no fence. `AdmitWrite` answers `WriteAdmitted` (admission and the locked re-check have already refused a fenced epoch). Every other operation goes to the backend's `run`.

Create `packs/machine-pack/daemon/MachinePack/Host/Local.hs` (new) exporting `localHostBackend :: LocalHostSettings -> Backend` with `containment = NoProcessProfile` and `settle` a no-op. Every Git call passes `machineGitOptions = GitOptions ["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "-c", "commit.gpgsign=false"]`. The operations:

- `Provision selector` resolves the base on the machine. When the ledger already records a commit for the workspace, it reopens that worktree at the recorded commit and never re-resolves the selector, so a replay converges even if a reference has moved. Otherwise, with `repository` the admitted command's `HostedRepository`: when the selector equals `repository.base` it is used as is; when it differs, admission accepted it only because it is an exact commit (a partition successor's explicit base), and the host provisions only if `reachableFrom machineGitOptions repository.source repository.base selector` is `Right True`, that is, the commit is in the local object store and is the entry's base commit or an ancestor of it; otherwise it answers `RefusedByMachine UnknownRepository` and creates nothing. It then calls `openWorktreeAt WorktreeAt {stateDirectory = stateDirectory </> "workspaces", agent = principal, key = resource, repository = repository.identity, source = repository.source, base = selector, git = machineGitOptions}` (always a separate worktree, whatever `repository.placement` says), which resolves the selector with `git rev-parse --verify <selector>^{commit}` in the source's object store and creates the worktree at that commit. An unresolvable selector answers `RefusedByMachine UnknownRepository`. The host then reads the `AGENTS.md` files at the commit with `git ls-tree` and `git show`, as `localWorkspaceHost` does, builds the bundle with `mkInstructionBundle 65536` (the existing instruction bound), and retains it in the workspace's host directory. It answers `Provisioned` with the commit and the instruction bundle; `recordReceipt` records the workspace's commit (the `provisioned` map admission reads) before it writes that receipt. Every later command for the workspace carries `base = Just commit`, and admission checks it against that record.
- `ReadFile` and `ListFiles` call `checkedPath`, `readWorktreeFile` with the `MachinePack.Bounds` receipt content total, and `listWorktreeFiles` (`git ls-files -z --cached --others --exclude-standard` in the worktree, never following a symbolic link). A listing whose encoding would exceed the frame bound answers `RefusedByMachine (CeilingExceeded OutputBytes)`.
- `ReplaceFile replacement` calls `replaceWorktreeFile` and answers `FileReplaced` with a `FileReceipt` whose `state` is `EditApplied`, or `EditRefused` on a digest conflict. Its `result` and `expected` use `contentDigest`, its `fingerprint` is `versionedDigest "shikigami.machine-replacement/1"` over the binding digest, the operation id and the replacement, its `target` is derived from the relative path, and its `instructionDigest` is `bundleDigest` of the bundle retained at provisioning (the same bundle `Provisioned` sent, which the central admission snapshot uses). Its `operationId`, `attemptId` and `generation` come from the binding's `ToolDispatch` origin; a `ReplaceFile`, read, Git or process command whose origin is `SiteControl` answers `RefusedByMachine MalformedCommand`, and a provisioning, fence, write-admission or cleanup command accepts either origin.
- `GitStatus`, `GitDiff` and `GitCommit` call `worktreeStatus`, `worktreeDiff` (bounded by the receipt content total, truncation marked) and `commitWorktree` (trailers `Shikigami-Agent`, `Shikigami-Operation` and `Shikigami-Machine`), and answer `GitObserved` and `GitCommitted`.
- `Cleanup` calls `removeWorktree` (keeping the run branch) and removes the host directory; a second `Cleanup` answers `CleanedUp`.
- `LaunchProcess _ _`, `ObserveProcess` and `CancelProcess` answer `RefusedByMachine UnqualifiedContainment` (admission already refuses them; this is the second check). `Integrate _` answers `RefusedByMachine (OutsidePolicy IntegrationClass)`.

`recover` is `run`: every local-host operation is either an observation or idempotent (reopen, replace by content comparison, commit convergence by trailer, removal), so `withHost` re-executes each admitted command without a receipt, in admission order, before the first session and emits `machine.host.recovered` with the count.

Wire the host into the daemon. The executable `shikigami-machine` lives in `packs/machine-distribution` (EP-1); its `run` path builds the `MachineSessionHandler` from the `daemon` sublibrary. Replace EP-2's stub executor: `onCommand` stays plan 120's handler, which admits, calls `recordAdmitted` and enqueues on `HandlerEnv.admitted`, and `consume` runs the pool over that queue; `onFence` calls `applyLedgerFence` and returns only after the fence is durable, so the client's next frame is handled after it; `onSessionOpened session`, which the client runs after the `Welcome` fences are applied, calls `resendUnacknowledged host session`. This is the only resend path; EP-2's ledger only retains receipts and answers duplicate commands. The backend is `localHostBackend` when the policy's containment is `NoProcessTools`.

Finally, add the fixture driver. Add a sublibrary `library test-support` to `packs/machine-pack/machine-pack.cabal` (new in this plan, as `packs/flow-pack-initiative` has one; it may depend on `machine-pack:protocol`, `machine-pack:daemon`, `warp`, `warp-tls` and `wai-websockets`) holding `packs/machine-pack/test-support/MachinePack/Test/Driver.hs` (new). It is a fake gateway that speaks EP-1's protocol and needs no PostgreSQL: it listens for WebSocket over TLS on `127.0.0.1` with a self-signed certificate generated per test, writes the enrollment state the daemon expects (machine id, key, gateway pin) into a temporary state directory the way EP-1's `enroll` leaves it, answers `Hello` with `Challenge` and verifies `Proof` with EP-1's signed-message function, sends `Welcome` with a chosen fence list, sends `Command` frames built from a fixture binding, sends `Ack`, can drop the connection at a chosen point, and appends every frame it receives to `frames.jsonl`. Add `packs/machine-pack/test/MachinePack/HostSpec.hs` (new) to the pack's test suite with a test group named `MachineHost` that runs on macOS and Linux with no container. It builds a fixture repository in a temporary directory with two commits, writes an approvals file with a `machine` section of `NoProcessTools` naming the fixture repository and approving the fixture agent with `workspace.read`, `workspace.edit` and `workspace.git`, starts the real daemon executable (`cabal list-bin machine-distribution:exe:shikigami-machine`) against the driver with `PG_CONNECTION_STRING` unset (the development shell exports it, and the daemon refuses to start with a database setting), and checks the cases listed under Validation and Acceptance. Add an import test in the same suite that reads every source of the `daemon` sublibrary and of the daemon executable in `packs/machine-distribution` and fails if any imports `MachinePack.Store`, `Shikigami.App`, `Hasql.*`, `Kiroku.*` or a module whose name ends in `Store`.

### Milestone 2: the `Physical` extraction

This milestone has no prerequisite in the initiative. It refactors only the stock supervisor and may run at any time, including before EP-1. At its end the database-free physical steps live in one module with explicit inputs, in a sublibrary that cannot name the database, and the single-host deployment behaves exactly as before.

Create the public sublibrary in `shikigami-workers/shikigami-workers.cabal`:

```cabal
library physical
  import: common
  visibility: public
  hs-source-dirs: physical
  c-sources:
    cbits/workspace-collector.c
    cbits/workspace-files.c
  exposed-modules:
    Shikigami.Workspace.Allocation
    Shikigami.Workspace.Collector
    Shikigami.Workspace.ContainedFile
    Shikigami.Workspace.Git
    Shikigami.Workspace.GitCapture
    Shikigami.Workspace.GitObjects
    Shikigami.Workspace.Integration
    Shikigami.Workspace.Physical
    Shikigami.Workspace.Systemd
  build-depends: aeson, base, bytestring, containers, directory, filepath, process, shikigami-core, text, time, unix
```

Move those module files from `shikigami-workers/src/Shikigami/Workspace/` to `shikigami-workers/physical/Shikigami/Workspace/` with `git mv`, remove them and the two C sources from the main library stanza (keep `cbits/workspace-socket.c` there), add `shikigami-workers:physical` to the main library's `build-depends`, and add a `reexported-modules:` list naming the moved modules to the main library so every existing importer, test and pack compiles unchanged. Take the exact `build-depends` from what the moved modules import; add only what they need. Move `reconcileCollector`, the one database-bound function of `Collector`, to the main library (into `Supervisor`, its caller, exporting it for `WorkspaceProcessStoreSpec`). Split `Provision` the same way: its native identity steps (`inspectNativeIdentity`, `createNativeIdentity`), its marker steps (`readMarker`, `writeMarker`) and the copy step of `provisionRoots` move into `Physical`; `provisionWorkspaceProfile`, its reservations and its transactions stay in `Provision` in the main library. Leave `Cleanup`, `Profile`, `Supervisor`, `FileProvider`, `GitProvider` and `Transfer` in the main library.

Then write `Shikigami.Workspace.Physical` (new) in the public `shikigami-workers:physical` sublibrary, at `shikigami-workers/physical/Shikigami/Workspace/Physical.hs`. Each function takes explicit inputs and returns a result or a refusal, with no `AppEnv`, pool, `Transaction` or authority argument:

```haskell
data WorkspaceDirectories = WorkspaceDirectories {files :: !FilePath, metadata :: !FilePath, scratch :: !FilePath}

-- | Materialize the private copy at @base@ from objects reachable from it in
-- the source object store. The source working tree and index are never opened.
provisionPrivateCopy :: WorkspaceLocator "repository-source" -> WorkspaceCoordinate "git-object" -> WorkspaceDirectories -> IO (Either ProvisionError ProvisionMarker)
ensureManagedIdentity :: ProcessProfile -> IO (Either ProvisionError ManagedIdentity)

readContained :: WorkspaceDirectories -> WorkspaceCoordinate "relative-path" -> Int -> IO (Either FileError (Maybe ByteString))
listContained :: WorkspaceDirectories -> Int -> IO (Either FileError [(WorkspaceCoordinate "relative-path", GitMode)])
-- | Prepared receipt fsynced in metadata before atomic publication; applied after.
replaceContained :: WorkspaceDirectories -> Int -> Replacement -> FileReceipt -> IO (Either FileError FileReceipt)

gitStatus :: WorkspaceDirectories -> ProcessProfile -> IO (Either WorkspaceError CapturedTree)
gitDiff :: WorkspaceDirectories -> WorkspaceCoordinate "git-object" -> WorkspaceCoordinate "git-object" -> Int -> IO (Either WorkspaceError ByteString)
gitCommit :: WorkspaceDirectories -> GitCommitRequest -> GitAuthor -> UTCTime -> OperationId -> IO (Either WorkspaceError GitCandidate)

launchSupervised :: SystemdProfile -> WorkspaceDirectories -> ProcessRecord -> IO (Either SystemdError ())
observeSupervised :: WorkspaceDirectories -> ProcessRecord -> IO (Either CollectorError (Maybe ProcessReceipt))
cancelSupervised :: ProcessRecord -> IO (Either SystemdError ())

integrateExact :: WorkspaceBinding -> Request -> [(WorkspaceBinding, GitRecord)] -> (WorkspaceCoordinate "relative-path" -> IO ()) -> IO (Either WorkspaceError Aeson.Value)
removeOwned :: FilePath -> IO (Either FileError ())
```

`WorkspaceDirectories` is new in `Physical`. `ProvisionError`, `ProvisionMarker` and `ManagedIdentity` are defined in `Provision` today; move their definitions into `Physical` and re-export them from `Provision` so its importers are unchanged. `integrateExact` is `Integration.planIntegration` with its current signature (`Request` is `Shikigami.Workspace.Integration.Request`). The bodies are the sequences the callers run today. `replaceContained` is the prepared-then-applied sequence inside `FileProvider.replaceFileFor` (`writePrivateReceipt`, `replaceContainedFileOwned` under `withWorkspaceLock`, then the applied receipt). `gitCommit` is the sequence inside `GitProvider.runGitToolFor` over `captureGitTree`, `storeTree`, `storeCommit` and `publishCommit`. `launchSupervised`, `observeSupervised` and `cancelSupervised` wrap `startCollector` and `startProcess`, `readCollectorReceipt` with `collectorFailed`, and `stopProcess`; `observeSupervised` returns a receipt only when the collector fact records `DescendantsSettled`. Use the exact argument types the current code uses where they differ from this sketch; the sketch fixes the shape (explicit inputs, no database), not every name.

Refactor the callers one at a time, running the worker suite after each: `systemdSupervisorBackend`'s five fields point at `Physical` functions (test backends keep instrumenting the record); `FileProvider.readFileFor` and `replaceFileFor` call `readContained`, `listContained` and `replaceContained`; `GitProvider.runGitToolFor` and `nativeGitBackend` call the Git functions; `Provision.provisionWorkspaceProfile` calls `provisionPrivateCopy` and `ensureManagedIdentity` while keeping `reserveProcessProfileTx`; `Cleanup.cleanupWorkspace` calls `removeOwned`. Every store transaction, authorization, fingerprint check and receipt publication (`publishProcessReceipt`, `publishFileReceipt`, `reconcileFileEffect`) stays where it is. Register `lib:physical` for `shikigami-workers` in the Nix cohort by regenerating `nix/qualification/cohort.json` with `tools/qualification/export-cohort.py` (see `tools/qualification/README.md`) and update `docs/architecture/packages.md` to name the sublibrary and its rule.

Add a test case to `shikigami-core/test/Shikigami/PackageArchitectureSpec.hs`: the `library physical` stanza of `shikigami-workers` lists none of `hasql`, `hasql-pool`, `hasql-transaction`, `kiroku-store`, `pgmq-hasql`, `keiro-pgmq` and `shikigami-migrations`, and no source under `shikigami-workers/physical/` imports `Shikigami.App`, `Shikigami.Authority`, `Hasql.*`, `Kiroku.*` or a module whose name ends in `Store`. Plant a forbidden import in a scratch copy first to see the case fail, then remove it.

### Milestone 3: the contained backend

This milestone needs Milestones 1 and 2. It is the first to link `shikigami-workers:physical` from the pack, which is the point ADR 0135 asks to record; the Decision Log entry of 2026-12-01 records it. At its end a Linux machine whose approvals declare `SystemdProcess` runs edits, Git, integration and supervised validation commands through `Physical`, with local deadlines and whole-cgroup cancellation that do not depend on the central connection, and a Nix attribute builds the daemon for `aarch64-linux` guests.

First define the two process payload types the contract assigns to this plan. `MachineOperation` and `MachineOutcome` name them, so they live in the `machine-pack:protocol` sublibrary, in `MachinePack.Protocol`, under its SDK-only rule. EP-1 compiles that module first, so EP-1 adds them exactly as specified here, and this milestone gives them behavior:

```haskell
-- | What the central side may choose for one launch of an approved rule. The
-- rule (program, arguments, inherited environment) comes only from the
-- machine's approvals file; there is no program, argv, environment or
-- directory field.
data LaunchInput = LaunchInput
  { seconds :: !Natural,     -- requested run time; admission: <= min rule deadline, processSeconds
    outputBytes :: !Natural  -- requested prefix bound; admission: <= min rule output limit, outputBytes
  }

mkLaunchInput :: Natural -> Natural -> Either Text LaunchInput

-- | The bounded stdout and stderr prefixes of one process. 'BoundedContent' is
-- MachinePack.Protocol's base64-carried bounded byte type.
-- Together they are at most the receipt content bound of 'MachinePack.Bounds'.
data ProcessOutput = ProcessOutput {stdout :: !OutputPrefix, stderr :: !OutputPrefix}

data OutputPrefix = OutputPrefix {bytes :: !BoundedContent, truncation :: !OutputTruncation}

noOutput :: ProcessOutput
boundedOutput :: Int -> ByteString -> ByteString -> ProcessOutput
```

The constructors are private; `mkLaunchInput` and the JSON decoders refuse zero and an `outputBytes` above the receipt content total. The ceiling check lives in admission (plan 120's check 10): `seconds` must not exceed the smaller of the rule's deadline and `processSeconds`, and `outputBytes` the smaller of the rule's output limit and `outputBytes`. The host does not repeat that check, but it enforces the resulting deadline physically, through the deadline guard and `RuntimeMaxSec`. `boundedOutput limit out err` keeps both streams whole when they fit, and otherwise gives each stream at most half the limit plus whatever the other leaves unused, marking `OutputTruncated` on a cut stream. A view that is not settled carries `noOutput`.

Add `shikigami-workers:physical` to the `daemon` sublibrary's `build-depends` and create `packs/machine-pack/daemon/MachinePack/Host/Contained.hs` (new) exporting `containedBackend :: ContainedSettings -> IO (Either ContainmentError Backend)`. It succeeds only when the policy's containment is `SystemdProcess`, `systemdBootIdentity` succeeds, the profile identity renders, cgroup v2 is writable, and the daemon runs as root (the same preconditions the stock supervisor has; `tests/workspace/probe-root-apple.sh` checks them in a guest). Its `containment` is `SystemdCgroupV2` with the properties identity. Otherwise the daemon refuses to start and logs `machine.host.containment_unavailable` with the failed check; it never falls back to the local-host backend for a policy that declares `SystemdProcess`. EP-1's `Hello` carries the declared profile.

The contained backend's workspace directories are `WorkspaceDirectories` under the state directory, named from the `WorkspaceRef` resource. `Provision selector` resolves the selector in the source object store with the same rules as the local-host backend (a recorded commit is reused, and an exact-commit selector that differs from the entry's base is provisioned only if it is reachable from that base, else `RefusedByMachine UnknownRepository`), checks it with `GitObjects.readCommit`, calls `provisionPrivateCopy` with the resolved repository's source and that commit, reads the instruction bundle at the commit, then calls `ensureManagedIdentity` with a uid from the policy's `identities` range; the uid reservation is written to the workspace's provision marker before the identity is created and is reused on retry, never reallocated. It answers `Provisioned` with the commit and the bundle, which `recordReceipt` records as above. `ReadFile`, `ListFiles`, `ReplaceFile`, the Git operations, `Integrate workspaces` (each named workspace provisioned here, which admission checks) and `Cleanup` call the matching `Physical` functions and fill the same outcomes as the local-host backend, with the same `FileReceipt` derivation and the same origin rule.

`LaunchProcess rule input` builds a `ProcessRecord` from the admitted rule (`processPolicyCommand`), with `deadline` the earlier of the envelope deadline and now plus `input.seconds`, `unit` from `processUnit`, and the binding digest, attempt and generation from the binding's `ToolDispatch` origin. Under the workspace lock it writes the record to the workspace's host directory (fsync, atomic rename) and calls `launchSupervised`, which places the deadline guard in front of the command and sets `RuntimeMaxSec` from the remaining seconds, as `Systemd.processArguments` does today; then it releases the lock. A record already present for the command is never launched again ([ADR 0101](../adr/0101-process-intent-decoding-preserves-launch-and-receipt-uncertainty.md)). The pool worker then observes the record every second, outside the lock, with or without a session, until `observeSupervised` returns a receipt that proves descendant settlement and complete output, and answers `ProcessObserved view output` with phase `ProcessSettled`, that receipt, and `boundedOutput input.outputBytes` over the collector's private output files. A collector failure answers phase `ProcessUnresolved`. So a `LaunchProcess` stays in flight until its process settles; its receipt is written and sent when it does, including after its deadline passed while disconnected (`ProcessTimedOut`), and is resent from the next `onSessionOpened`. `ObserveProcess` answers the current view without waiting (`ProcessRunning` with `noOutput`, or the settled view and output). `CancelProcess` calls `cancelSupervised`, waits until the collector reports `DescendantsSettled`, and answers the settled view (termination `ProcessCancelled`). Every view passes `validView`, and every receipt's bounded content stays within the `MachinePack.Bounds` total.

`settle` for `FenceOwner` cancels every launched, unsettled record of the workspace, waits for `DescendantsSettled` on each (bounded by the latest of their deadlines), lets their `LaunchProcess` workers retain their receipts, and only then returns. `applyLedgerFence` triggers the same cancellation in the background after the fence is durable. The daemon's `run` path picks `containedBackend` when the policy declares `SystemdProcess` and `localHostBackend` when it declares `NoProcessTools`.

Build the daemon for Linux guests. Add a package attribute `packages.shikigami-machine` in `flake.module.nix` (beside `packages.shikigami-runtime` and `packages.shikigami-workspace-prototype`) that builds `machine-distribution:exe:shikigami-machine` from the same frozen source and lock. Do not add it to `nix/qualification-package.nix`'s `prototypeExecutables`: that file asserts the seven `shikigami-*` packages, and neither pack package uses that prefix. Build it with `bash tests/workspace/build-apple.sh packages.aarch64-linux.shikigami-machine`, or on the configured remote builder when Cabal stalls (FRIC-21).

Extend the Linux fixture. Add `tests/workspace/prototype/Machine.hs` (new) to the `other-modules` of `tests/workspace/prototype/workspace-linux-fixture.cabal`, with `machine-pack:test-support` as a dependency, and a `machine` arm in `tests/workspace/prototype/Main.hs` that runs the Milestone 1 driver against the daemon in the guest. Add `--machine` to the accepted modes of `tests/workspace/run-apple.sh` (the mode check on line 7) and `tests/workspace/run-linux.sh`. The `run-apple.sh` mode copies the `packages.aarch64-linux.shikigami-machine` output into the guest beside the fixture runtime. In `run-linux.sh` the mode writes an approvals file with a `SystemdProcess` machine section naming the fixture repository's checkout and the fixture payload's rule, a second file with `NoProcessTools`, a systemd unit for the daemon, runs the fixture arm, and prints one line per case and a final count.

### Milestone 4: restart and recovery

This milestone needs Milestone 3. At its end the daemon's recovery is proven at each side of an accepted process command, and EP-3 is Complete.

At start, after `recoverLedger` and before the first session, `withHost` calls the contained backend's `recover` for each admitted command without a receipt. For a `LaunchProcess` it reads the launch record: with no record, the launch never happened and the command runs normally; with a record, it resumes the launch worker's observation without launching, and the settled view becomes the command's receipt; if neither the unit nor any collector evidence exists for the current boot (after a reboot), it answers `ProcessObserved` with phase `ProcessUnresolved` and never relaunches. A launch record that does not decode stops the daemon with `machine.host.record_corrupt` and the path, as a corrupt ledger record does. Non-process commands re-execute idempotently as on the local-host backend; `replaceContained` reconciles a prepared receipt without an applied one by reading the published file's digest, never by writing again. Then the session opens and `onSessionOpened` calls `resendUnacknowledged`, which sends every retained receipt. Add the restart cases to the `--machine` mode.


## Concrete Steps

Work from the repository root, `/Users/shinzui/Keikaku/bokuno/shikigami`, inside the development shell (`nix develop`). The pack's test suite is written as `machine-pack-test`; use the name EP-1 gave it. Daemon tests unset `PG_CONNECTION_STRING`, which the development shell exports.

Milestone 1, on the Mac:

```bash
cabal build shikigami-core:local-host machine-pack:daemon machine-pack:test-support machine-distribution:exe:shikigami-machine
cabal test shikigami-core-test --test-options='-p "/local host/"' --test-show-details=direct
env -u PG_CONNECTION_STRING cabal test machine-pack-test --test-options='-p "/MachineHost/"' --test-show-details=direct
```

Expected: the `local host` group passes with its previous case count, and the `MachineHost` group prints its cases (names under Validation and Acceptance) and a nonzero pass count. A successful empty selection is not evidence.

Milestone 2, anywhere, then in a disposable Apple container:

```bash
cabal build shikigami-workers
cabal test shikigami-workers-test --test-options='-p "Workspace"' --test-show-details=direct
cabal test shikigami-core-test --test-options='-p "/package architecture/"' --test-show-details=direct
bash tests/workspace/run-apple.sh --prototype
bash tests/workspace/run-apple.sh --git
bash tests/workspace/run-apple.sh --workspace-gates
```

Expected: every `Workspace*Spec` group passes with its previous count; the new package-architecture case passes; the three modes end with `Workspace Linux prototype passed (10 cases)`, `Workspace Linux process and local Git prototype passed (13 cases)` and `Workspace-owned native gates passed (22 cases)`. A changed count is a regression.

Milestones 3 and 4, in a disposable Apple container:

```bash
bash tests/workspace/build-apple.sh packages.aarch64-linux.shikigami-machine
bash tests/workspace/run-apple.sh --machine
```

Expected transcript shape after Milestone 4:

```text
machine-provision: PASS (private copy at approved base; source working tree unread)
machine-edit: PASS (prepared receipt retained before publication; applied receipt sent once)
machine-commit: PASS (exact tree and commit identities; changed paths)
machine-process: PASS (contained validation; collector fact; descendants settled)
machine-cancel: PASS (detached SIGTERM-ignoring descendant; cgroup empty before settled)
machine-offline-deadline: PASS (deadline passed while disconnected; ProcessTimedOut retained; resent once)
machine-fence: PASS (FenceOwner settled the running cgroup before FencedAndSettled; later command StaleEpoch)
machine-welcome-fence: PASS (fence in Welcome applied before the first command; queued command StaleEpoch)
machine-restart: PASS (daemon killed after completion before send; one receipt; one unit)
machine-ledger-restart: PASS (daemon killed after ledger write before send; one receipt resent)
machine-working-tree: PASS (planted marker absent from private copy, ledger and frames)
machine-unqualified: PASS (NoProcessTools; LaunchProcess refused UnqualifiedContainment; edit and commit completed)
Machine host qualification passed (12 cases).
```

The runner copies the evidence directory out on exit; `frames.jsonl` and the ledger copy in it are the retained evidence. If the Nix build stalls at two cores, build the Haskell executables on the configured remote builder (FRIC-21) and keep the Apple guest for the runtime.

After every milestone:

```bash
just haskell-conventions
just domain-value-types
just kernel-fitness
cabal build api-baseline shikigami shikigami-agent-run shikigami-core
just api-baseline
just keiro-gate
```

`just kernel-fitness` must pass with the pack's layout (see Surprises & Discoveries). `just api-baseline` must report no change: this plan exposes no new module from the core's main library (`core-exposed-modules`) and changes no pinned surface. A new module in `shikigami-core:local-host` or `shikigami-workers:physical` is not a pinned surface. `just keiro-gate` must report no workflow-body change.


## Validation and Acceptance

Milestone 1 is accepted when the `MachineHost` group passes on macOS with these cases, each driven through the real daemon executable by the fixture driver.

- **Provision.** `Provision` with the approvals entry's base selector (a branch name in the fixture) answers `Provisioned` with the commit the branch named and the fixture's `AGENTS.md` bundle, and the ledger records that workspace and commit. Moving the branch and replaying a `Provision` for the same workspace returns the recorded commit. A later command whose `base` differs from the recorded commit is refused `UnknownRepository` by admission. For a second workspace, `Provision` with an exact-commit selector that is an ancestor of the entry's base (a partition successor's explicit base) answers `Provisioned` with that commit; `Provision` with an exact commit that is on another branch not reachable from the base, or that is absent from the object store, answers `RefusedByMachine UnknownRepository` and leaves no worktree, branch or ledger record. The worktree under the daemon state directory contains exactly the tree of the resolved commit (`git -C <worktree> diff --quiet <base>` and no untracked files), is on a branch `shikigami/<agent>/<suffix>`, and the source checkout's branch, `HEAD` and `git status --porcelain` are byte-identical before and after.
- **Edit.** `ReadFile` returns the base content and its `contentDigest`. `ReplaceFile` with that digest yields a `FileReplaced` receipt with `EditApplied` whose `result` matches the written bytes and whose `instructionDigest` is the digest of the bundle `Provisioned` returned. Replaying the same `Command` frame yields a byte-identical `Receipt` and no second write. A stale `expected` yields `EditRefused`.
- **Git.** `GitStatus` lists the changed path, `GitDiff` shows it, and `GitCommit` yields a commit whose parent is the base, whose tree equals `git rev-parse <commit>^{tree}` and whose changed paths are exactly the edited file. A second attempt of the same operation converges on the same commit.
- **Ordering.** For every command the driver checks, at the moment the `Receipt` frame arrives, that the ledger already holds that receipt.
- **Ledger restart.** The daemon is killed with `SIGKILL` after the ledger write and before the send. A test hook in the host, enabled only by a test setting, pauses there. After restart the driver sees exactly one `Receipt` for the command, sent from `onSessionOpened`, and `resendUnacknowledged` reports one resent. After `Ack`, a further reconnection resends nothing.
- **Bounds.** A file larger than the `MachinePack.Bounds` receipt content total is returned truncated with truncation marked, and no receipt's bounded content exceeds that total. No received frame exceeds the 2 MiB frame bound.
- **Uncommitted file (IR-20 acceptance 9).** Before provisioning, the test writes `UNCOMMITTED-MARKER-<random>` into a tracked file of the source checkout (modified, not staged), into a new untracked file, and into a third file it stages with `git add`. After provisioning, reading and listing every path, status, diff and a commit, the marker appears nowhere under the worktree, nowhere in the ledger directory, and in no line of `frames.jsonl`. The untracked and staged files are not listed, and the source's `git status --porcelain` is unchanged.
- **Fence.** `FenceOwner` with a valid intent answers `FencedAndSettled` with a proof that `matchesFence` accepts; the ledger holds `fencedBelow = newEpoch`; a later command at the old epoch is `StaleEpoch`. A second `FenceOwner` for the same transfer operation, from a new attempt, is answered with the identical retained outcome and writes nothing. A fence in `Welcome` makes a command queued before it `StaleEpoch` when it reaches the pool.
- **No process tools and no hooks.** `LaunchProcess` that bypasses admission through a test-only host entry is answered `UnqualifiedContainment`. A `post-checkout` and a `post-commit` hook installed in the source checkout that write a file never run.
- **Imports.** The import test passes.
- **Observability.** The daemon's log contains `machine.host.receipt_retained`, `machine.host.receipt_sent`, `machine.host.resent`, `machine.host.recovered` and `machine.host.refused` with the command id, operation class and outcome constructor, and contains no file content, path under the state directory, command argument or environment value.

Milestone 2 is accepted when the worker suite, the new package-architecture case and the three native modes pass with unchanged counts, and the native runs show duplicate launch, worker restart, supervisor restart, cancellation, completion recovery, denials, capture loss, authority denial, Git upgrade, Git recovery and Git denial passing as [docs/operations/workspaces.md](../operations/workspaces.md) records.

Milestone 3 is accepted when, in the guest, `machine-provision`, `machine-edit`, `machine-commit`, `machine-process`, `machine-cancel`, `machine-offline-deadline`, `machine-fence`, `machine-welcome-fence`, `machine-working-tree` and `machine-unqualified` pass.

- **`machine-process`.** The fixture payload runs under the policy's systemd profile, and the receipt carries the boot and invocation identities, `DescendantsSettled` and `OutputCollected`. The payload's read of a path outside its root fails.
- **`machine-cancel`.** `CancelProcess` arrives while the payload's `setsid` descendant ignores `SIGTERM`. The receipt reports `ProcessCancelled` and `DescendantsSettled`, and no process of the unit's cgroup survives.
- **`machine-offline-deadline`.** The driver closes the socket after `LaunchProcess` is admitted, and the deadline passes. The ledger gains the `LaunchProcess` receipt with `ProcessTimedOut` while no session exists. On reconnection exactly one `Receipt` for it arrives, with a `ProcessOutput` whose prefixes are within the content total.
- **`machine-fence`.** `FenceOwner` arrives while a payload runs in the workspace. The answer is `FencedAndSettled` only after the cgroup is empty, and the process receipt is retained.
- **`machine-unqualified`.** With the `NoProcessTools` file, `Hello` declares `NoProcessProfile`, `LaunchProcess` is refused with `UnqualifiedContainment`, and `ReplaceFile` and `GitCommit` succeed.

Milestone 4 is accepted when `machine-restart` and `machine-ledger-restart` also pass. In `machine-restart`, the daemon is killed with `SIGKILL` after the collector fact exists and before the receipt is sent; after restart, `frames.jsonl` holds exactly one `Receipt` for the command and `systemctl list-units` shows one unit for its fingerprint. The full mode then prints `Machine host qualification passed (12 cases).`, and the three native modes still print ten, thirteen and twenty-two. Running on the optional amd64 guest is additional evidence only (FRIC-22).


## Idempotence and Recovery

Each fixture mode creates its own disposable guest and removes it on exit, so rerunning is safe; the Mac tests use temporary directories only and never touch an operator's state directory or checkout other than the fixture repository they create. `executeAdmitted` is idempotent per command id because the ledger returns a retained receipt instead of executing again, and each operation is idempotent per operation: provisioning reopens the same worktree and never resets it; replacement compares content; a commit converges by its operation trailer; a launch record is never launched twice; cleanup of a removed workspace succeeds. A corrupt ledger or launch record stops the daemon with the path and changes nothing; the operator inspects the state directory and restores the file or, after confirming centrally that the command was superseded, removes its directory. Milestone 2 is additive first: create the sublibrary and `Physical` beside the existing code, switch one caller at a time with the worker suite green after each, and delete duplicated IO only when its last caller is gone; `git mv` keeps history, and the `reexported-modules` list keeps every importer compiling while modules move. A local-host worktree left by a failed test is removed with `git worktree remove --force <path>` and `git branch -D <branch>` in the fixture repository.


## Interfaces and Dependencies

Prerequisites. Milestone 1 needs EP-2 Complete ([plan 120](120-enforce-local-machine-policy-over-typed-bound-commands-with-a-retained-ledger.md)): `MachinePack.Policy` (`MachinePolicy`, `HostedRepository`), `MachinePack.Admission` (`AdmissionState {machine, fences, inFlight, provisioned}`, `FenceView`, `AppliedFence`, `appliedFence`, `admitCommand`, `AdmittedCommand` and its read views including `retriedFence`), `MachinePack.Ledger` (`openLedger`, `recoverLedger`, `lookupCommand`, `recordAdmitted`, `recordReceipt`, `recordAck`, `applyFence`, `fenceOutcomeCommand`, `admissionState`, `unacknowledgedReceipts`) and `MachinePack.Handler` (`HandlerEnv` with its `admitted` queue, `machineHandler`). Through it, Milestone 1 also needs EP-1's `MachinePack.Types` (`MachineId`, `MachineCommandId`, `ContainmentProfile`, `OperationClass`, `MachineRefusal`, `CeilingKind`), `MachinePack.Protocol` (`CommandEnvelope`, `CommandBinding`, `MachineOperation`, `ReceiptEnvelope`, `MachineOutcome`, `FenceEnvelope`, the frames and the signed-message function), `MachinePack.Bounds`, `MachinePack.Identity`, the session client with `MachineSessionHandler` (including `onSessionOpened`) and `sendReceipt`, and the daemon executable in `packs/machine-distribution`. Milestone 2 needs nothing from the initiative. Milestone 3 needs Milestones 1 and 2; Milestone 4 needs Milestone 3. EP-4 milestone 3 (the real-use gate) needs Milestone 1; EP-4 milestone 4 and EP-5 need this plan Complete. EP-4 is not a prerequisite: the fixture driver speaks the protocol.

Supplied to other children. EP-4 receives, through the protocol, the outcomes listed in Context and Orientation, filled as follows. `FileReplaced` carries a `FileReceipt` with the machine-derived `fingerprint` (`shikigami.machine-replacement/1`) and `target`. `Provisioned` carries the resolved commit and the instruction bundle. `Fenced (FencedAndSettled proof)` carries a proof that `matchesFence` accepts, with `fencedBelow = newEpoch`, the transfer operation id and the outcome retained, and a retry of the same transfer gets the same outcome. `ProcessObserved view output` always satisfies `validView`, and `output` stays within the receipt content total. This plan specifies `LaunchInput` and `ProcessOutput` (Milestone 3); EP-1 declares them in `MachinePack.Protocol` as specified, and EP-2's ceiling check reads `LaunchInput`. EP-5 reads the host's log events and, from the ledger, the per-command states.

Contract alignment. The Integration Points revised on 2026-12-01 adopted this plan's three earlier requests: `Provisioned` carries the instruction bundle (and the machine resolves the base), a retried `FenceOwner` for the transfer that set the retained fence is admitted and answered from the ledger, and this plan is the only owner of resending, through `onSessionOpened`. They also place `Shikigami.Workspace.Physical` in the public `shikigami-workers:physical` sublibrary with its source under `shikigami-workers/physical/`, as this plan does.

Modules and files this plan creates:

- **`shikigami-core:local-host`.** `shikigami-core/local-host/Shikigami/Workspace/Local/Steps.hs`.
- **`shikigami-workers:physical`.** `shikigami-workers/physical/Shikigami/Workspace/Physical.hs`, plus the moved `Allocation`, `Collector`, `ContainedFile`, `Git`, `GitCapture`, `GitObjects`, `Integration` and `Systemd`.
- **`machine-pack:daemon`.** `MachinePack.Host`, `MachinePack.Host.Local` and `MachinePack.Host.Contained`.
- **`machine-pack:protocol`.** The behavior of `LaunchInput` and `ProcessOutput` (`mkLaunchInput`, `boundedOutput`, `noOutput`), declared there by EP-1.
- **`machine-pack:test-support` (new sublibrary) and the pack's tests.** `MachinePack.Test.Driver` and `MachinePack.HostSpec`.
- **Linux fixture.** `tests/workspace/prototype/Machine.hs`.

Files it edits:

- **Local host.** `shikigami-core/local-host/Shikigami/Workspace/Local/Worktree.hs` and `Adapters.hs` (they call the steps; behavior unchanged), and `shikigami-core/shikigami-core.cabal`.
- **Workers.** `shikigami-workers/shikigami-workers.cabal`, and `Supervisor`, `FileProvider`, `GitProvider`, `Provision` and `Cleanup` (IO moves beneath `Physical`).
- **Architecture records.** `shikigami-core/test/Shikigami/PackageArchitectureSpec.hs`, `docs/architecture/packages.md`, and `nix/qualification/cohort.json` (regenerated).
- **The pack and distribution.** `packs/machine-pack/machine-pack.cabal`, and the `shikigami-machine` executable's `run` path in `packs/machine-distribution`.
- **Nix.** `flake.module.nix` gains `packages.shikigami-machine` (Milestone 3).
- **Linux qualification.** `tests/workspace/prototype/Main.hs`, `tests/workspace/prototype/workspace-linux-fixture.cabal`, `tests/workspace/run-apple.sh`, and `tests/workspace/run-linux.sh`. `nix/qualification-package.nix` is not changed.

Core types are consumed unchanged: `WorkspaceRef`, `WorkspaceCoordinate`, `WorkspaceLocator`, `Replacement`, `FileReceipt`, `contentDigest`, `ProcessRecord`, `ProcessReceipt`, `ProcessView`, `GitRecord`, `GitCandidate`, `ProcessPolicy`, `ProcessProfile`, `TransferIntent`, `FenceProof`, `FenceOutcome`, `transferFingerprint`, `matchesFence`, `providerReceiptFor`, `ClaimOwner`, `StateRevision`, `RepositoryId`, `mkInstructionBundle` and `bundleDigest`. No new Hackage dependency is added; the driver's TLS and WebSocket libraries are those EP-1 adds (`warp-tls` and the cohort's `websockets`, `wai-websockets` and `tls`). The systemd backend remains the one plan 96 selected, and the fixture verifies effective containment rather than assuming a property is supported.


## Revision Notes

2026-12-01: Reconciled with ADR 0135, ADR 0136 and the MasterPlan's 2026-12-01 Integration Points. The plan now has two backends. The new Milestone 1 is the local-host backend on `shikigami-core:local-host`, runnable and accepted on macOS, which EP-4's real-use gate needs. The `Physical` extraction is Milestone 2, with no prerequisite. The contained backend is Milestone 3 and restart and recovery is Milestone 4. Modules move from `Shikigami.Machine.*` in core and workers to the pack's `MachinePack.*` daemon-side sublibrary. The executor is the contract's `executeAdmitted :: HostEnv -> AdmittedCommand -> IO MachineOutcome` on a bounded pool, with ledger-before-send and resend on every session. `FenceOwner` settles running cgroups before fencing, and ledger-only fences are applied before the next frame, with `fencedBelow` as the successor's epoch. The physical modules are linked through a new `shikigami-workers:physical` sublibrary, chosen after checking their database imports. The plan adds an uncommitted-file test that runs on the Mac, `MachinePack.Bounds`, the `kernel-fitness` and `api-baseline` checks, and three contract changes for the MasterPlan. Later the same day the plan was aligned with the revised Integration Points:

- the `packs/machine-pack` sublibraries and the `packs/machine-distribution` executables;
- base resolution on the machine, with `Provisioned` returning the commit and the instruction bundle;
- `CommandOrigin`;
- fence retries answered from the ledger;
- `onSessionOpened` as the only resend path;
- `LaunchInput` and `ProcessOutput`;
- the per-receipt content total;
- the `aarch64-linux` daemon attribute in Milestone 3 instead of a `nix/qualification-package.nix` edit.
