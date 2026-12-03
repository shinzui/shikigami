---
id: 122
slug: place-assignments-on-machines-and-relay-durable-commands-with-absence-and-partition-fencing
title: "Place assignments on machines and relay durable commands with absence and partition fencing"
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
      verdict: "changes-requested"
      note: "ADR 0027 justification ended with ADR 0133; enqueue cannot converge on time-stamped envelopes; lost Command frames stay Delivered; partition transfer misuses FencedAndSettled."
  revisions:
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-02T00:00:55Z
      mode: "update"
      note: "Reconcile with ADR 0135 site port, digest convergence, redelivery and the real-use gate"
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-02T04:55:05Z
      mode: "implement"
      note: "M1: kernel workspace-site port, site on grants/bindings/admissions, both roots refuse, PartitionProof"
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-02T08:45:21Z
      mode: "implement"
      note: "Milestone 3 rehearsal repeated with Claude Code as the model (plan 144)"
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-03T03:48:50Z
      mode: "implement"
      note: "Relay workspace.exec to contained machines for local-operator runs"
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-03T13:39:13Z
      mode: "implement"
      note: "EP-4 M4: partition relocation, live fences, Linux packaging, ADR 0141; native relay cases moved to plan 123"
---

# Place assignments on machines and relay durable commands with absence and partition fencing

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Today every governed workspace operation runs on the host that runs the agent. Under the local-operator trust tier, `shikigami-agent-run` edits and commits in a Git worktree on the operator's own Mac. In a worker, the edit, Git and process adapters reserve their effects in PostgreSQL and perform them on the worker's host, handing process launches to `shikigami-workspace-supervisor` over a Unix socket on the same host. Nothing can send that work to another machine, and nothing says what happens when the machine doing the work is unreachable.

After this plan, an operator can name a *site* for a run: the central host, as today, or a machine enrolled through the `packs/machine-pack` pack. On the operator's Mac, `shikigami-machine-agent-run --site machines:mac-b` (the agent-run command composed with that pack) runs a real declared agent whose edits and commit happen on a second Mac, `mac-b`, through the `shikigami-machine` daemon running there. The commit exists only on `mac-b`. The model calls, the durable workflow and every PostgreSQL row stay on the operator's Mac. The kernel learns only that a workspace has a site and that a pack can serve a site; everything that knows what a machine is lives in the pack.

The plan also defines what absence means. A machine that is disconnected leaves its commands queued and the affected execution unresolved; nothing becomes failed because time passed. A lost command frame is sent again on the next session, and the daemon's ledger makes that safe. A transfer away from a machine that cannot be reached starts the successor in a new workspace at an explicit approved base, records a pending fence that the old machine applies before anything else when it returns, and lets the old machine's late results settle only the former attempt's accounting.

You can see it working three ways. The pack's PostgreSQL suite (`cabal test machine-pack-test --test-options='-p MachineRelay -j1'`) runs remote edits through an in-process fake daemon and shows provisioning before any other command, settlement once, convergence of a redelivered dispatch, redelivery after a lost frame, absence that stays queued and unresolved, and revocation. The real-use gate (Milestone 3) is the operator running a real agent across two real Macs. The final milestone repeats the partition cases against the contained daemon in Linux Apple containers. This plan is EP-4 of [MasterPlan 21](../masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md).


## Progress

- [x] Milestone 1: The kernel workspace-site port exists. `Shikigami.Workspace.Site` defines `WorkspaceSite`; grants, bindings and admission snapshots carry a site additively; a golden test proves a default-site binding's JSON and digest are byte-identical to today's; `FlowPack.workspaceSites` exists; `Shikigami.Workspace.ConfiguredHost` and `Shikigami.Agent.Trust` resolve a non-central site through the composed registrations and refuse the six listed cases before anything is reserved; `FenceOutcome` has `SupersededAcrossPartition` and every consumer handles it; `just api-baseline` passes after reviewed re-pins. Done 2026-12-01. The worker refuses a selected pack site until Milestone 4, and both inspection cases in `shikigami-workers-test` fail at HEAD as well (FRIC-137).
- [x] Milestone 2: The relay check passes. The command, fence and relocation tables exist; `enqueueCommandTx` converges on the origin key by a request digest; the site host provisions through `Provision` and builds the admission from the `Provisioned` commit and instruction bundle before any other command; the gateway redelivers every unsettled command on each new session, wakes on `LISTEN` with the stated fallbacks, and acknowledges receipts it has recorded; `MachinePack.Site` and `MachinePack.Relay` run local-operator edits, reads and Git operations against an in-process fake daemon; late receipts settle through a function extracted from the workers' `publishProcessReceipt`, `publishFileReceipt` and `publishGitReceipt`. The MasterPlan's relay check is checked off. Done 2026-12-01. The command store landed with `CommandStoreSpec` (8 cases). `MachinePack.Site`, `MachinePack.Relay` and the shared `Shikigami.Workspace.Publication` landed with `MachinePack.RelaySpec` (12 cases), and the pack suite passes (107 cases). Publication into a real uncertain attempt through `dispatchedToolRouting` has no test yet; the Milestone 3 real-use gate is its first end-to-end run (Decision Log).
- [ ] Milestone 3: Real-use gate. On the operator's Mac, `shikigami-machine-agent-run` (added to `packs/machine-distribution`) under the local-operator tier, with a confirmed grant for the site `machines:mac-b`, runs a real declared agent that edits a file and commits on a second real Mac running `shikigami-machine` with the local-host backend; the commit exists only on that Mac; every command is settled and the action record shows each decision. Rehearsed 2026-12-01 on one Mac, with loopback standing in for the two machines and a scripted OpenAI-compatible endpoint standing in for the model; the shell's OpenAI key was refused with HTTP 401. `shikigami-machine-agent-run` exists. The rehearsal found five defects, each fixed with a test in the code's owning plan (Surprises & Discoveries). After the fixes, all five evidence items hold; Artifacts and Notes records them. On 2026-12-02 the same rehearsal ran with a real model, Claude Code as the Skill's model through `--set behavior.provider=claude-code` ([plan 144](144-run-claude-code-and-codex-as-governed-skill-model-providers-through-a-per-run-mcp-bridge.md), "Milestone 4 rehearsal"), and the five items held again; the gate no longer needs an API key. The gate itself, two real Macs, remains the operator's action.
- [x] Milestone 4 (2026-12-03; the native relay cases moved to plan 123, and the worker is the Kikan distribution's; Decision Log, 2026-12-03): Supervised placement and partition. `shikigami-machine-worker` (added to `packs/machine-distribution`) places a grant's workspace on a machine through `ConfiguredHost`, reserving through the workspace stores; a transfer during a partition starts the successor in a new workspace on an explicit approved base and returns `SupersededAcrossPartition`; pending fences in `Welcome` are applied before anything else; late receipts settle only the former attempt; revocation refuses new commands and retries while unresolved ones stay inspectable. The Nix attributes `shikigami-machine-gateway`, `shikigami-machine-worker` and `shikigami-machine-admin` build for `aarch64-linux`, and the `--machine-relay` mode passes in Linux Apple containers. The initiative ADR is written and EP-2's ADR gains the central half of the unqualified-platform refusal.
  In progress. On 2026-12-03 the worker gained its first machine-site path (Decision Log, 2026-12-03).
  - `0fa59bfa` adds per-agent catalog descriptors and makes `resolveRunCapabilities` resolve with them.
  - `7ef85a78` adds `WorkerSiteRun`'s `request`, `reserve` and `active` callbacks, `workspaceRefForRequest`, `configuredWorkerWorkspaceHost` (which the stock worker now calls) with one routing adapter per site descriptor, and `machineSiteHost`'s worker branch. In that branch the machine provisions at the grant's approved commit before the worker reserves the row, and the bundle must be the approved one.
  - The pack SDK now re-exports `Shikigami.Workspace.Catalog` and `Shikigami.Workspace.Settings`, whose types `WorkerSiteRun` already carried.
  - Evidence: three `machine relay` cases and two `worker workspace sites` cases pass. `just keiro-gate`, `just kernel-fitness` and `just api-baseline` pass.
  - `4d016bb3` holds a session until its pending fences are applied; `345c29e0` has the gateway admit late receipts through the configured agent directory.
  - A worker's `workspace.edit` replace is now reserved centrally before its command row exists. The machine site prepares the receipt the machine will return (`preparedReplacement`, whose fingerprint is `MachinePack.Protocol.replacementFingerprint`, which the daemon's hosts also use). `WorkerSiteRun.reserveFile` checks the dispatch as the supervised adapters do, then authorizes the exact site action `workspaceSiteFileAction` and reserves and registers the effect. The gateway records the machine's receipt through `recordSiteFileReceiptTx` in the settle transaction. Central file recovery no longer pages a site's registrations.
  - Evidence: `RelaySpec` has two more cases, a reserved replacement recorded at settlement and a mismatched receipt left unsettled. `WorkspaceFileProviderSpec` has one more: the real `reserveFile` in an accepted attempt refuses a substituted input, another attempt's receipt and a denied grant, and reserves its own dispatch idempotently. The machine pack passes 132 of 132, the distribution 6 of 6, and the workers 301 of 303 (the two FRIC-137 cases). The gates pass.
  - A worker's `workspace.git` commit is now reserved the same way.
    - `WorkerSiteRun.reserveGit` shares `reserveFile`'s dispatch checks. It reserves a `GitRecord` on the expected parent, under `siteGitProfileDigest` of the site, and authorizes `workspaceSiteGitAction`.
    - The gateway records the result through `GitStore.recordSiteGitTx` (planned under the name `recordRelayedGitTx`). A commit moves the record to applied. A commit that made nothing, or a machine refusal, moves it to refused, because the machine publishes in the same step it commits. A machine refusal of a reserved replacement records it refused (`refuseSiteFileTx`).
    - The central Git scanner skips a site's commits.
  - Evidence: `RelaySpec` gained three more cases, the machine pack passes 135 of 135, `WorkspaceFileProviderSpec` gained a commit case, and the workers pass 302 of 304 (the two FRIC-137 cases).
  - A worker's `workspace.exec` run is now reserved as a `site-process` effect (Decision Log, 2026-12-03). `WorkerSiteRun.reserveProcess` authorizes `workspaceSiteProcessAction`, and the gateway records an ended or refused launch through `recordSiteProcessTx`. Evidence: two more `RelaySpec` cases (a refused launch is recorded; an unresolved one stays reserved and blocks), and a process case in `WorkspaceFileProviderSpec`.
  - A session's follow-up now resumes the session's workspace at the site (Decision Log, 2026-12-03). `WorkerSiteRun.request` names the earlier workspace through `findFollowupWorkspaceTx`. The machine site answers from that workspace's settled provisioning (`MachinePack.Store.inspectOriginTx`) and sends nothing. `reserve` asks the allocation action and the new exact action `workspaceSiteFollowupAction`, then records the admission through `admitFollowupTx`, which already requires every earlier assignment and effect there to be settled. Evidence: a `RelaySpec` case (the follow-up sends nothing; a workspace never provisioned is refused) and a `WorkspaceTransferSpec` case over a real session (a live earlier execution, an unsettled effect and a denied action each refuse; then the follow-up is admitted, converges on retry, and its own tool call reserves a process).
  - A connected machine's workspace now passes to a session's successor (Decision Log, 2026-12-03).
    - `WorkerSiteRun` gained `beginTransfer`, `retainFence` and `admitWrite`, the central half of the supervisor's fence owner without its lock.
    - `MachinePack.Site.machineTransfers` is the worker root's `SiteHost.transfers`. For a connected machine it freezes the workspace, relays `FenceOwner` under the old owner and epoch, and retains the fence. A machine that is not connected answers `FenceUnresolved` and nothing is begun.
    - `routedWorkspaceTransfers` sends a site's workspace to its route and any other to the supervisor client. The worker installs it.
    - A successor's `request` resumes the handoff's workspace through `successorWorkspaceTx`. Its `reserve` asks `workspaceSiteSuccessorAction` and records `admitSuccessorTx`.
    - Evidence: a `RelaySpec` case and a `WorkspaceTransferSpec` case.
      - `RelaySpec`: a machine never connected begins nothing; a connected one is fenced once, under the old owner and epoch, and a retry converges.
      - `WorkspaceTransferSpec`, over a real session: a denied transfer freezes nothing; the freeze converges; an unsettled effect holds the fence back; the successor is admitted alone; the former owner's writes are refused; and the router.
  - A transfer away from a machine that is gone now relocates the successor (Decision Log, 2026-12-03, partition).
    - `machines relocate --transfer --base --operator` records the operator's explicit base in `machine_relocations`. The same base converges, and another is refused with `relocation-conflict`.
    - The machine route answers from the recorded pending fence first, then fences a connected machine, then relocates once a base exists. Relocating begins and freezes the transfer, records the pending fence, supersedes the former owner's queued and delivered commands in one transaction (`relocateAcrossPartitionTx`), and answers `SupersededAcrossPartition` through the new `WorkerSiteRun.relocate`.
    - The kernel side:
      - `HandoffProof`, which encodes a settled handoff as its bare `FenceProof`.
      - `HandoffStage` `TransferRelocated`, with the `transfer-partition` session payload.
      - `OwnershipProvider.transfer`, `establishOwner`, `verifyTransferSourceTx` and `TransferSessionOwnership` take a `HandoffProof`. `ownershipFingerprint` keeps its bytes for a settled handoff.
      - `resumeHandoff` waits only for the executions to end, not their receipts.
      - `successorWorkspaceTx` answers `RelocatedWorkspace`. Both the worker-site and the central host allocate the relocation's workspace under `relocationAssignment`, and later assignments resume it through `admitFollowupTx`.
    - Evidence:
      - `RelaySpec`: no base and nothing begun; the relocation converges or conflicts; one pending fence; the queued command superseded; still relocated after reconnection, with no `FenceOwner` sent.
      - `WorkspaceTransferSpec` over a real session: relocate refuses before the freeze and for an unapproved base; the former workspace stays frozen and refuses the former owner; the successor allocates the new workspace at the base and its follow-up resumes it.
      - `WorkerSessionHandoffSpec`: `resumeHandoff` establishes through a partition and refuses a proof naming the same workspace.
      - `WorkspaceSiteSpec`: the `HandoffProof` encodings.
  - A fence recorded during a session now reaches the machine at once. Recording it notifies the machine's channel. The delivery loop sends each unsent pending fence as a `Fence` frame before any further command, and logs `machine.relay.fence.sent`. The gateway accepts a `FenceApplied` outside `Welcome` only for a fence still pending for that machine. A superseded command's late receipt is acknowledged and stored, and the command stays `CommandSuperseded` (Milestone 2's `settleCommandTx`). Its publication goes through `publishToolResult`, which records `AccountingOnly` for a superseded or committed attempt. No test publishes such a receipt into a real execution yet; that is `late-receipt-accounting` under `--machine-relay`. Evidence: `RelaySpec` (a live fence applied within three seconds; a late receipt in the partition case).
  - The initiative ADR is [ADR 0141](../adr/0141-machine-absence-is-a-queued-state-and-a-transfer-across-a-partition-starts-over-at-an-explicit-base.md). [ADR 0139](../adr/0139-a-machine-admits-a-command-only-within-the-intersection-of-its-binding-and-its-approvals-file.md) now records the central half of the unqualified-platform refusal (`admitMachine`, and no `workspace.exec` adapter). The plan named `0137`, which EP-1 had taken.
  - The `--machine-relay` mode is not built. Its cases move to plan 123's three-guest matrix (Decision Log, 2026-12-03, native relay cases).
  - The central executables build for Linux (Decision Log, 2026-12-03, packaging). `packages.aarch64-linux.shikigami-machine-central` passed `bash tests/workspace/build-apple.sh` in about 11 minutes and produced a 1.18 GB closure. The attributes are `shikigami-machine-gateway`, `shikigami-machine-admin`, `kikan-shikigami-worker`, and `shikigami-machine-central` for all three. A first attempt stalled in Cabal's configure step (FRIC-21) and was stopped. The configured remote builder accepts only `x86_64-linux`, so it is no fallback for `aarch64-linux`.
  - Milestone 4 is complete. The real-use gate (Milestone 3) is the operator's remaining action.


## Surprises & Discoveries

- The local-operator tier has no `WorkspaceSettings` or `WorkspaceGrant`. `Shikigami.Agent.Trust.lightComposition` resolves a sealed `LocalGrant` (`shikigami-core/src/Shikigami/Trust/LocalOperator/Grant.hs`) from the approvals file or the grant store. Its local-host adapters (`shikigami-core/local-host/Shikigami/Workspace/Local/Adapters.hs`) reserve nothing in the PostgreSQL workspace stores; they ask the run's authority and append to the action record. So in that tier the site is named with `--site`, and "reserve exactly as the local counterpart does" means "ask the run's authority and record". The MasterPlan contract now records this. Evidence: read at `b3cb6342` on 2026-12-01.
- `KernelBoundarySpec` forbids a pack package from shipping an executable or taking the `shikigami-` prefix. It also forbids its main library from depending on anything but `shikigami-core:flow-sdk` and `shikigami-core:pack-sdk`, or on `warp` or `wai`. The contract therefore places the machine code in `packs/machine-pack`, the gateway and relay in its `gateway` sublibrary (which may depend on `shikigami-workers`), and the executables in `packs/machine-distribution`.
- `FlowPack` is pinned by the `flow-sdk` surface through `Shikigami.Flow.Sdk` (`api-baseline/goldens/exports/flow-sdk.txt`), not by `pack-sdk`. `WorkspaceBinding` derives its JSON generically, and `WorkspaceGrant` has only a generic `FromJSON` that refuses unknown fields. Both facts are now in the contract.
- `publishProcessReceipt` takes a `SupervisorRuntime` and reconciles the supervisor's own process record before it publishes. `publishFileReceipt` and `publishGitReceipt` read registered rows that the local-operator tier never writes. Their shared attempt-phase logic therefore has to be extracted before the relay can reuse it (Milestone 2).
- Under full parallel load, `shikigami-core-test` loses 17 to 23 `TypeSafeDecisionSpec` cases to "decision provider attempt timed out", and the Postgres-backed suites time out the same way. On one thread core passes all 859 and core's Postgres suite all 564; this is FRIC-72 and FRIC-130. Both `shikigami-workers` inspection cases hang before the listener starts, also on HEAD `8be60b56` with this change stashed (FRIC-137). Evidence: runs of 2026-12-01.
- The `shikigami-workspace-prototype` executable in `tests/workspace/prototype/Adaptive.hs` does not compile at HEAD: its positional `AgentRunDeps` construction predates fields added since. This milestone updated its `configuredWorkspaceHostWithTransfers` call but left the rest. `cabal build all` therefore fails only on that executable (FRIC-138).
- A listener thread that wrapped `waitForNotifications` in `try @SomeException` also caught the `AsyncCancelled` that `withAsync` sends, so the listener reconnected forever and the first relay run hung until its timeout. The listeners in `MachinePack.Relay` and `MachinePack.Site` now rethrow any `SomeAsyncException`. Evidence: the first `RelaySpec` run of 2026-12-01.
- The Milestone 3 rehearsal's first run failed with `UnsupportedReplay` right after provisioning. The execution snapshot decoder in `shikigami-core/src/Shikigami/Execution/Transcript.hs` admitted only the two kernel workspace providers, so a machine admission (provider `shikigami.machines/1`) could be written but never read back. It now admits, at a pack site, any provider bounded like a resource, and still only the kernel's two at the central site. `ExecutionTranscriptSpec`'s workspace-admission case checks both. Owner: Milestone 1 (the site carried by `WorkspaceAdmission`). Evidence: rehearsal of 2026-12-01.
- Every daemon session ended after 30 to 60 seconds and reconnected. The gateway's default heartbeat (30 seconds) equals Warp's idle timeout, and Warp counts only traffic it sees. With a 5-second heartbeat, which every test used, replies kept the connection alive, so no test noticed. The gateway now pauses Warp's timeout once a session is authenticated; before that, Warp's timeout and the handshake deadline apply, and after it two unanswered heartbeats end the session. `machine-distribution-test` gained a case with a 70-second heartbeat that fails at 30 seconds without the fix. The daemon also now logs `machine.daemon.session.ended` with the reason. Owner: plan 119 (EP-1). Evidence: rehearsal of 2026-12-01; the fixed daemon then held one session for seven minutes.
- `diff` showed nothing for a file the run had created, because `git diff HEAD` leaves out untracked paths. The central local host had the same gap. `worktreeDiff` (`shikigami-core/local-host/Shikigami/Workspace/Local/Steps.hs`) now records untracked, unignored paths as intended additions in the worktree's own index first. The central adapter calls it too, which also gives it `--no-ext-diff --no-textconv`. `worktreeStatus` sorts its paths, because Git lists untracked ones last. Owner: plan 121 (EP-3) Milestone 1. Tests: `MachineHost`'s Git case and `local host`'s commit case.
- Evidence item 4 asks that each machine record entry name its command. `machine.command.settled` named only the capability, tool and outcome, and a machine refusal wrote no entry at all. Both now carry the command id. A refusal writes `machine.command.refused` with the refusal's kind. A commit's entry names the commit, and the site also writes the generic `commit.created` kind with the site. Owner: Milestone 2 (`MachinePack.Site`). Test: `RelaySpec`'s new record case, which also checks that no entry names a path.
- Evidence item 1 asks that the run's final lines name the commit and the site. For a machine site, `reportLocalRun` printed the central checkout's path and no commit, because it read only the kinds the central host records. It now prints `repository … at site <site>` for a pack's site, and prints a `commit.created` entry that carries a site with that site. Owner: this milestone.
- The Linux `workspace.exec` rehearsal (2026-12-03) found two relay defects. First, a machine refusal the waiting tool had already answered was published later with different text: "the machine refused: path-unavailable" instead of the tool's sentence. Publication conflicted with the attempt's recorded result (`AttemptConflict`) and was retried every five seconds without end. The site and the relay now share `MachinePack.Site.refusalMessage`. Second, a gateway built before the central runtime could not decode a queued launch envelope, which omits limits the run did not ask for. The delivery loop dropped the store's error, so the machine received nothing and nothing was logged. Delivery and publication now log `machine.relay.delivery.unavailable` and `machine.relay.publication.unavailable`. `docs/operations/machines.md` lists the relay's events and tells operators to run the gateway built with the central runtime. Owner: this plan.

## Decision Log

- Decision: The daemon is thin and the central runtime keeps all durable bookkeeping. Every reservation, epoch, receipt row and attempt stays in PostgreSQL; the machine returns receipts that the central runtime records.
  Rationale: IR-20 requires that the daemon hold no central credential. Reusing the existing stores and the existing independent late-receipt path keeps one owner of epochs and attempts and reuses the recovery contract in [ADR 0060](../adr/0060-safe-recovery-spends-new-attempts-and-retains-independent-receipts.md).
  Date: 2026-11-04

- Decision: Absence is the durable state `Queued` or `Delivered` on the command and an uncertain attempt with a pending receipt on the execution. A timeout is never a failure; only a receipt or a refusal from the machine moves a command to a terminal state.
  Rationale: The request states that a timeout alone never counts as failure and that a lost acknowledgement stays unknown until the machine's retained receipt settles it. The execution owner already models dispatched uncertainty with a retained cursor and reservation ([ADR 0054](../adr/0054-execution-attempts-own-dispatch-fences-and-generation-wakes.md)).
  Date: 2026-11-04 (wording updated 2026-12-01: `Delivered` is also an absence state)

- Decision: A transfer away from a disconnected machine allocates a new workspace for the successor at an explicit approved base and records a pending fence. The old workspace is frozen; its queued commands are superseded; the fence is delivered in the `Welcome` frame and applied before any command or receipt is exchanged.
  Rationale: [ADR 0063](../adr/0063-handoffs-establish-epochs-only-after-fences-and-versioned-owner-receipts.md) forbids a successor writing the same resource before the former writer is fenced and settled. A partition makes that proof unobtainable. A new workspace is a different resource, so the successor needs no fence proof from the absent machine. Since 2026-12-01 the outcome is `SupersededAcrossPartition`, never `FencedAndSettled`.
  Date: 2026-11-04

- Decision: The remote adapter's wait releases the runtime capacity permit through the existing executor finalizer while the root's usage stays held.
  Rationale: [ADR 0109](../adr/0109-runtime-capacity-admission-shares-accepted-attempt-fences.md) says long external execution holds no capacity transaction and that a trusted local finalizer may release the exact permit after local dispatch has unwound without settling unknown root usage. A machine absent for hours must not hold a deployment-wide execution slot, and it must not free its root's budget either.
  Date: 2026-11-04

- Decision: Reconcile this plan with the 2026-12-01 Integration Points of MasterPlan 21, which wins wherever they differ.
  - **Site, not placement.** Where a workspace lives is a kernel *site* (`Shikigami.Workspace.Site`, `CentralSite | PackSite provider target`). `WorkspaceRepository.source` keeps its type, and no new type is named `Placement` or `RepositorySource`.
  - **Code location.** The machine code lives in `packs/machine-pack`. Its main library holds `MachinePack.Site`, the registration, the remote adapters and the command store. Its `gateway` sublibrary holds `MachinePack.Gateway` and `MachinePack.Relay`. The executables this plan adds, `shikigami-machine-agent-run` (Milestone 3) and `shikigami-machine-worker` (Milestone 4), live in `packs/machine-distribution`.
  - **Kernel additions.** The kernel gains only the site port, the `site` fields, the `FenceOutcome` constructor, the handoff stage and proof, the non-central refusals and EP-4's own SDK additions.
  - **Additive wire changes.** Every binding, grant and snapshot change is additive under [ADR 0011](../adr/0011-defaulted-agent-fields-preserve-journal-codec-compatibility.md) and [ADR 0133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md), with hand-written codecs and a golden digest test. ADR 0027 is no longer cited.
  - **Convergence (review finding 3).** Enqueue converges on the command's origin key by a `request_digest` over binding and operation only, returning the original command.
  - **Redelivery (finding 4).** Every unsettled command, `Queued` or `Delivered`, is re-sent on each new session.
  - **Wakes.** Waiting uses `LISTEN` with a 5-second gateway fallback and a 2-second adapter fallback.
  - **Partition outcome (finding 7).** A partition transfer returns `SupersededAcrossPartition` with a `PartitionProof`.
  - **Real-use gate.** A real-use gate across two Macs (Milestone 3) precedes the contained-daemon work.
  - **Grants in the local-operator tier.** The site is named with `--site` and enters the grant digest only when it is not central. A central grant, stored or from the approvals file, never covers a machine site.
  - **Command origin.** Commands carry a `CommandOrigin`: `ToolDispatch` for dispatched tools, `SiteControl` for provisioning, fencing, write admission and cleanup.
  - **Machine-resolved base.** The machine resolves the base. `Provision` carries a `BaseSelector`, `Provisioned` returns the commit and the instruction bundle, and nothing else is sent until it settles.
  - **Explicit base for a partition.** It is supplied through the pack verb `machines relocate`. `TransferIntent` keeps its shape.
  - **Settlement reuse.** Settlement reuses the workers' publication checks through functions extracted from `publishProcessReceipt`, `publishFileReceipt` and `publishGitReceipt`, and does not duplicate them.
  - **Repository evidence.** Evidence reads for a repository that any grant places on a non-central site are refused when the worker starts.
  Rationale: The user's decisions of 2026-12-01 ([ADR 0135](../adr/0135-machine-daemons-ship-as-a-pack-behind-a-kernel-workspace-site-port.md), [ADR 0136](../adr/0136-a-machine-local-policy-is-the-local-operator-approvals-file.md), and the real-use gate), the 2026-11-30 review findings, and the contract's revision of the same day, which adopted the origin, transfer-route, relocation, handoff-proof and machine-resolved-base rules. `SiteControl` replaces invented attempt identities, which [ADR 0085](../adr/0085-attempt-fencing-retains-its-owner-token-and-generation-scope.md) forbids. `machines relocate` avoids changing the fingerprinted `TransferIntent`. The startup evidence refusal is the earliest point at which the conflict is known.
  Date: 2026-12-01

- Decision: Milestone 1 split the site port into two modules. `Shikigami.Workspace.SiteValue` holds `WorkspaceSite`, `SiteProvider`, `SiteTarget`, their parsers, printers and codecs, and is internal to `shikigami-core`. `Shikigami.Workspace.Site` re-exports it and adds the registration, context, host, refusal and `selectSite`. Only `Shikigami.Workspace.Site` is re-exported by the main library and `pack-sdk`, and only it is listed in `kernel.sdkModules`.
  Rationale: `Types`, `Settings`, `Instructions`, `Grant` and `Runtime` carry the value, and `Site` imports `Grant`, `Settings` and `Admission` for its context. One module would be an import cycle. Packs still see one module.
  Date: 2026-12-01

- Decision: Milestone 1's composition arguments are records. `lightComposition` takes `LightSites {registrations, appEnv}`, with `noLightSites` for callers that serve only the central site; a site needs an `AppEnv` for its `SiteContext`, and a composition without one refuses a pack site. `configuredWorkspaceHost` and `configuredWorkspaceHostWithTransfers` take `WorkerSites {registrations, settings, record}`, with `noWorkerSites` for test and prototype callers; the worker passes `concatMap (.workspaceSites) packs`, `config.packSettings` and its PostgreSQL action record.
  Rationale: The plan named a bare list of registrations, but `SiteContext` also needs the pack settings, the action record and the application environment. A record keeps every caller's argument list stable when Milestone 4 adds what worker-side adapters need.
  Date: 2026-12-01

- Decision: `composeFlowRegistry` refuses two packs that register the same site provider, with `DuplicateSiteProvider provider pack pack`.
  Rationale: `selectSite` takes the first registration for a provider. Two would make the selected host depend on pack order, so composition refuses them as it already refuses duplicate flow names.
  Date: 2026-12-01

- Decision: The worker's central resolution refuses a grant at a pack site. Only `siteSelection` answers such a grant, so `activeSnapshot` and `current` never reach a central adapter for it. `loadWorkspaceAdmission` builds the admission with the binding's site.
  Rationale: The central path must not serve a workspace it does not host. Copying the binding's site keeps `matchesWorkspaceAdmission` true for the admission it builds.
  Date: 2026-12-01

- Decision: A `Playbook` declaration at a pack site is refused by `CodingAgentOffCentralSite`, because `codingAgentAccessOf` counts a playbook as a coding agent. Its step that names another repository is never reached, so that path needs no separate refusal. The central path's other-repository grants keep `CentralSite`.
  Rationale: The plan requires that refusal. The coding-agent guard already gives it, before anything is asked.
  Date: 2026-12-01

- Decision: The evidence check reads the policies' repositories through a new `evidencePolicyRepositories`, exported by `Shikigami.Repository.Evidence.Settings`, rather than by opening `EvidenceSettings`' fields.
  Rationale: `EvidenceSettings` is exported abstractly. A read-only view keeps it that way.
  Date: 2026-12-01

- Decision: Milestone 2's command store refines the plan's signatures. `deliverableCommandsTx` takes the session as well as the machine. It returns queued commands and delivered ones last sent on another session, so the gateway's fallback loop never resends what this session already has. A new session still receives every unsettled command. `markDeliveredTx`, `settleCommandTx`, `recordPendingFenceTx`, `markFenceAppliedTx` and `markPublishedTx` take the time, as the registry functions do, and an enqueue's time is the envelope's `issuedAt`. `settleCommandTx` also takes the session's machine and refuses a receipt whose binding names another machine. The errors gain `CommandUnknown`, `CommandReceiptMismatch` and `CommandReceiptConflict`, and `SettleOutcome` is `NewlySettled state | AlreadySettled`. `CommandRouting` is `ProcessRouting`, the routing the supervisor and file provider already retain.
  Rationale: Each refinement closes a gap the sketch left open. A gateway that resent every delivered command every five seconds would be bounded but wasteful. A receipt from one machine must not settle another's command.
  Date: 2026-12-01

- Decision: `settled_at` is set when a command is settled or refused, and when a superseded command's late receipt is kept. It stays unset for `unresolved`. So `unpublishedSettlementsTx` returns exactly what `publishMachineReceipt` can publish: a result, a refusal, or an accounting-only late receipt. A `CHECK` enforces it.
  Rationale: An unresolved outcome is not a tool result, and publishing it would end the attempt's uncertainty that the plan keeps until a receipt arrives.
  Date: 2026-12-01

- Decision: `shikigami.machine_fences` gains `fence jsonb not null`, the envelope as the machine receives it, and `pendingFencesTx` returns it.
  Rationale: `workspace_resource` joins a `WorkspaceRef`'s provider and resource with `/`. Provider coordinates such as `shikigami.machines/1` contain `/`, so the reference cannot be split back out of that text.
  Date: 2026-12-01

- Decision: `MachinePack.Protocol` exports the JSON codecs that frames already use (`commandValue`, `parseCommand`, `receiptValue`, `parseReceipt`, `fenceValue`, `parseFence`, and the binding, operation and outcome codecs). The store keeps exactly the JSON a machine receives.
  Rationale: A second codec would be a second vocabulary, which plan 119 forbids.
  Date: 2026-12-01

- Decision: The pack SDK facade gains what a site's main library needs to build its own capability runtime: `durableCapabilityRuntime` (new in `Shikigami.Capability.Provider`), the capability descriptor, tool descriptor, operation class, id and revision names, `RecoveryClass`, `ToolInvoiceCost`, `OperationContext`, `SkillAssignment`, `ExecutionSelection`, and the action-record names (`ActionRecord`, `RecordEvent`, `RecordEntry`, `TierLabel`, `mkRecordEntry`, `mkRecordKind`, `mkTierLabel`). The `pack-sdk` baseline is re-pinned.
  Rationale: `KernelBoundarySpec` limits `machine-pack`'s main library to the SDK surfaces, and without these names no pack can build a `SiteHost`.
  Date: 2026-12-01

- Decision: Tool commands are enqueued with routing `Nothing`. `MachinePack.Relay.publishMachineReceipt` derives the routing at publication through a new `Shikigami.Workspace.Publication.dispatchedToolRouting`. That function inspects the operation and execution, authorizes replay, reads the tool input and the model's response, and computes the continuation. It then calls the shared `publishToolResult`.
  Rationale: The routing's continuation needs a replay of the model's response, which only kernel internals in `shikigami-workers` can perform. The gateway sublibrary may use them, but the site in the main library may not.
  Date: 2026-12-01

- Decision: The gateway's replay authority is `identityLifecycleAdmission disabledDirectoryHandle`. It admits the compatibility identities that local-operator runs carry and refuses verified ones until a directory-backed gateway exists (Milestone 4).
  Rationale: Milestones 2 and 3 serve only the local-operator tier, and a gateway must not admit what it cannot verify.
  Date: 2026-12-01

- Decision: `runGateway` takes a `GatewayExtension` (`Logger -> AppEnv -> AppConfig -> IO (GatewayHooks, IO ())`) instead of hooks. The relay supplies its hooks and a background action, which the gateway races with its server. `onReceipt` also receives the session's `MachineId`.
  Rationale: `MachinePack.Relay` imports `MachinePack.Gateway`, so the gateway cannot name the relay. The hooks also need the gateway's `AppEnv`, which exists only inside `runGateway`. The store refuses a receipt from another machine only when it knows the session's machine.
  Date: 2026-12-01

- Decision: A run's machine workspace is derived, not minted. Its resource is `run-` followed by 32 hex characters of a versioned digest of run, machine and repository. Its provisioning operation id is derived the same way.
  Rationale: Provisioning the same run again, after a central restart, converges on its first command and the same workspace without a central row to remember it.
  Date: 2026-12-01

- Decision: Until Milestone 4, `machineSiteHost` refuses a worker root. A new `admitMachine` refuses, before any row exists, a target that is not an enrolled machine. It also refuses `workspace.exec`, with a profile-specific message when the machine has no process containment profile.
  Rationale: Supervised placement is Milestone 4's work. Process tools are not relayed in this delivery, so admitting them would mislead.
  Date: 2026-12-01

- Decision: The relay's four bounds are `TextSetting`s holding whole seconds, each with a contract default and validated range: `machines.relay.wait_seconds` (1..3600, 120), `command_seconds` (1..86400, 900), `gateway_fallback_seconds` (5..60, 5) and `adapter_fallback_seconds` (2..60, 2).
  Rationale: The lower bounds of the two fallbacks are the contract's ceiling on polling. A text setting gives each bound its own key and environment variable.
  Date: 2026-12-01

- Decision: The relay check (`MachinePack.RelaySpec`, 12 cases) drives `relayHooks` with an in-process fake daemon rather than over TLS. The fake keeps a ledger, resends unacknowledged receipts on each new session, and can lose a command frame or an acknowledgement. The check covers publication only at its boundary: a settled receipt without an execution is refused and stays unpublished, and a control command is recorded once after a central restart. Publication into a real uncertain attempt is first exercised end to end at the Milestone 3 real-use gate.
  Rationale: The session's transport is already proven by EP-1's session check. Execution fixtures that create an uncertain attempt live in `shikigami-workers`' test suite, and copying them into the pack would be a second fixture model. The real-use gate exercises the same path on a real run.
  Date: 2026-12-01

- Decision: Rehearse the real-use gate on one Mac before handing it to the operator. Loopback stands in for the two machines, separate checkouts (`central`, and its clone `machine-b`) for the two repositories, and a disposable PostgreSQL cluster for the operator's database. A scripted OpenAI-compatible endpoint, selected with `behavior.base_url`, stands in for the model. The rehearsal does not check the milestone off.
  Rationale: The gate is the first real use, and a defect found by the operator costs a second session across two machines. A scripted model makes each tool call, refusal and convergence deterministic. The shell's OpenAI key was refused, which only the operator can fix.
  Date: 2026-12-01

- Decision: The kernel's run summary does not read the machine pack's record kinds. The pack writes the generic `commit.created` kind, with a `site` field in place of a branch, and the summary prints the grant's site for a pack's site.
  Rationale: ADR 0129 keeps the kernel from depending on a pack. The machine's run branch is chosen on the machine and never reaches the central runtime, so the site names where the commit is.
  Date: 2026-12-01

- Decision: The gateway pauses Warp's idle timeout only after a session is authenticated, not for every WebSocket request. Warp resumes its timer when the application responds, so the pause is made inside the session.
  Rationale: Before authentication, nothing else bounds a slow client but the handshake deadline. Keeping Warp's timer until then keeps that protection. After it, heartbeats are the liveness check.
  Date: 2026-12-01

- Decision: The local-operator machine site now relays `workspace.exec` to a machine whose session reports a `SystemdCgroupV2` profile. This replaces the Milestone 2 refusal for such machines.
  - **The tool.** It is `run` at `workspace.exec:machine-1`, with input `{rule, timeoutSeconds?}`; the timeout defaults to 300 seconds. It sends `LaunchProcess` with a 64 KiB output request.
  - **Its answer.** The outcome (an exit code, `deadline expired` or `cancelled`) and the bounded stdout and stderr, in the local tool's shape.
  - **Late receipts.** The gateway answers them through the same `toolOperation`.
  - **Authorization.** The run's authority approves the call as `workspace.exec` `run`, so the operator's grant decides the capability. The rule itself, with its program, arguments and limits, is approved only by the machine's own approvals file, which the daemon checks at admission (check 9) along with the timeout (check 10).
    - The operator's approvals on the central Mac cannot name the rule. Loading them resolves each rule's program on that Mac and refuses a program that exists only on the machine (`MissingProgram`).
  - A machine without a profile is still refused before any row exists.
  - Milestone 4 keeps the worker-side process adapter, which reserves through `ProcessStore`.

  Rationale: The user chose real use before Milestone 4's hardening on 2026-12-02. A routine agent can now validate its edits on a Linux machine with the contained backend that plan 121 Milestone 3 added. `MachinePack.RelaySpec` covers admission, the relayed rule and limits, and the answer.
  Date: 2026-12-02

- Decision: `workspace.exec` `run` no longer defaults to 300 seconds and 64 KiB. A launch's limits are optional on the wire (`LaunchInput`), and the site sends only a `timeoutSeconds` the model gives.
  - Admission resolves an omitted limit to the smaller of the rule's and the machine's ceiling. It records the limits the launch runs with (`AdmittedCommand.launch`) and still refuses an explicit request above them (ADR 0139, amended).
  - This revises the decision of 2026-12-02 above.

  Rationale: The Linux rehearsal of 2026-12-03 showed that a fixed default refused every run of a rule shorter than 300 seconds or with less output, with `ceiling-exceeded`. The central side cannot pick a correct default: only the machine's approvals file knows the rule. The local supervisor's `workspace.exec` likewise takes only a rule.
  Date: 2026-12-03

- Decision: Milestone 4 starts with the worker-side site, in this order:
  1. per-agent capability overrides in the catalog;
  2. one line in the agent workflow;
  3. `workspaceRefForRequest`;
  4. `WorkerSiteRun` callbacks;
  5. `ConfiguredHost` and the worker;
  6. the pack's worker branch;
  7. an in-process test.

  Partition, pending fences, packaging and `--machine-relay` follow.
  - **Descriptors per agent.** `CapabilityCatalog` holds one revision per capability, so a machine grant's agent gets its own descriptors (`workspace.*:machine-1`) through `withAgentCapabilities` and `capabilitiesForAgent` in `Shikigami.Capability.Catalog`. `resolveRunCapabilities` passes `capabilitiesForAgent decl.name catalog`. `validateWorkspaceSettings` allows one grant per agent, so the agent decides the site.
  - **Workflow versioning.** No step is added, removed, renamed or reordered. An agent without an override resolves the same catalog, and a golden test holds its resolved JSON byte-identical. A site-grant run journaled before the change holds central descriptors, which the central adapters refuse for a non-central grant, so it fails closed. That is rule 4's test, and no patch is needed. `just keiro-gate` must pass.
  - **Startup.** `configuredWorkspaceHostWithSites` runs `selectSite` once per pack-site grant at worker start. The pure core routes `load` to the site host by agent and installs one routing adapter per site descriptor, which picks the site host by the snapshot's agent. A refused grant is logged and refused at load; the worker does not exit. Enrolling a machine or changing its containment profile needs a worker restart.
  - **Load.** It provisions first, then reserves. The kernel derives the workspace ref (`workspaceRefForRequest`, extracted from `reserveSiteWorkspaceTx` without changing its bytes). The site provisions that ref at the approved commit as an exact selector. Only after `Provisioned` settles does it call `WorkerSiteRun.reserve`, which checks the commit and instruction digest against the approved revision, reserves with `reserveSiteWorkspaceTx` at the grant's site, asks the allocation action and marks the binding ready. So the relay's commands and the binding row name the same ref.
  - **Not yet.** Session successors and follow-ups are refused in this step, `SiteHost.transfers` stays `Nothing`, and effects are not yet reserved through the process, file and Git stores.

  Rationale: This is the working local-operator path, extended with the central binding row that the transfer steps need. A Plan-agent design read on 2026-12-03 found the per-agent catalog to be the smallest change that leaves every central journal unchanged.
  Date: 2026-12-03

- Decision: The worker that serves machine sites is the Kikan distribution's `kikan-shikigami-worker`, not a new `shikigami-machine-worker`.
  - Its `Packs.hs` already composes `machinePack`, so since `7ef85a78` it composes every machine-site grant at start.
  - A `shikigami-machine-worker` composed as `workerRoleInfoWith [machinePack]` would have only the stock authority. That authority has decided nothing since the Kikan-En authority moved into `packs/kikan-shikigami-binding` on 2026-11-16, and plan 121 changed the Linux runner to the Kikan supervisor for the same reason.
  - `machine-distribution` therefore gains no worker. The Linux packaging builds the Kikan worker beside the gateway and admin attributes, and `--machine-relay` runs it.

  Rationale: A worker without the composed authority would refuse every allocation and tool action, so it could neither serve a run nor qualify one.
  Date: 2026-12-03

- Decision: The gateway's relay now admits replays through the configured agent directory, `identityLifecycleAdmission` over `startDirectory config.directorySettings`. This replaces the 2026-12-01 decision that used the disabled directory.
  - Since `7ef85a78` a worker run's tool commands carry its verified identity.
  - Under the disabled directory, every such run's late receipt failed `dispatchedToolRouting` with `RelayPublicationFailed` and was retried forever.
  - The directory refreshes beside the relay. A directory that cannot start stops the gateway.
  - Local-operator runs are unchanged under the default, disabled directory.

  Rationale: Publication must read the tool's invocation from the replay journal, so routing stored on the command row cannot replace the replay read. The directory is the same authority the worker checks, so the gateway admits exactly the identities the worker would.
  Date: 2026-12-03

- Decision: Worker-site effects are reserved in this order: `workspace.edit` replace first, then `workspace.git` commit, then `workspace.exec` run. Each follows the rules below, which a design read of the supervised adapters and stores established on 2026-12-03.
  - **Guards come first.** The central publishers and scanners (`publishFileReceipt`, `publishGitReceipt`, `publishProcessReceipt`, `Service.scan*`) skip rows whose binding is not at `CentralSite`. Today they page every row, and a machine row escapes them only because its metadata directory is missing on the central host.
  - **Replace** reserves through `reserveWorkspaceEffectTx` and `registerFileForOwnerTx` before enqueueing.
    - The prepared `FileReceipt` is exactly the one the machine will return: the fingerprint `shikigami.machine-replacement/1` moves into `MachinePack.Protocol` and is shared with the daemon, `result` is the content's digest, and `instructionDigest` is the admission bundle's.
    - A machine refusal is recorded as the prepared receipt with `EditRefused`, after the other fields are checked, never as the receipt the machine sent: on a conflict the machine reports the file's current digest.
  - **Commit** reserves a central `GitRecord` through `reserveAdmittedGitTx`. Its settlement uses a new factual transition, `GitStore.recordRelayedGitTx`, because the existing prepare and publication steps re-check the owner and would refuse a late receipt.
  - **Recording.** The gateway records a receipt through the owning store in the same transaction as `settleCommandTx`; recording needs no authority. A receipt that does not match its reservation settles the command and leaves the effect unsettled (fail closed), and is logged.
  - **Publication** calls `publishToolResult` with the machine's own rendering, not `publishFileReceipt` or `publishGitReceipt`. Those render central-shaped output, which would conflict with an answer the waiting tool already gave.
  - **Run is blocked.** The daemon resolves the rule into the `ProcessCommand` it fingerprints, and `ProcessView` does not carry that command, so a central `ProcessRecord` cannot satisfy `validProcessReceipt`. Reserving `workspace.exec` needs the daemon to echo its command and fingerprint, a protocol change to plans 120 and 121's daemon, decided when that slice starts.
  - **Exact authorization** asks a site action that names no process profile or inode. Kikan-En must map it.
  - **Contracts stay fixed.** The `machine-1` contracts keep their bytes: names, schemas and recovery classes are part of journaled scope digests.

  Rationale: These rules make the machine's effects visible to the central stores, so observations, transfers and fences see unsettled work, without changing any workflow body or journaled contract.
  Date: 2026-12-03

- Decision: A worker's `workspace.exec` run at a site is reserved as a `workspace_effects` row of a new kind, `site-process` (migration `0058-site-process-effects.sql`). This replaces the earlier entry's plan to have the daemon echo its resolved command.
  - The row holds a `SiteProcess`: the dispatch, the binding and instruction digests, the digest of the tool input and the routing.
  - `reserveSiteProcessTx` waits for the workspace's other effects, as every effect does.
  - The gateway records `SiteProcessSettled` when the machine reports that the process ended, and `SiteProcessRefused` when it refused to launch. An unresolved process stays reserved and blocks the workspace.

  Rationale: A supervised `ProcessRecord` must carry the resolved `ProcessCommand`, which only the machine knows. Echoing it would change the daemon's protocol for plans 120 and 121. The central row needs only to show that the workspace has unsettled work and how that work ended, and the existing pending-effect checks already cover every kind. The machine's output stays in its command row.
  Date: 2026-12-03

- Decision: A session's follow-up at a machine site resumes the session's workspace there. The site does not provision again.
  - The site reads the workspace's settled `Provision` by its origin. Enqueueing it again would conflict, because the request digest includes the binding's assignment.
  - Another run's admission at a site carries the site's own `LocalHostFilesV1` policy, not the central transferable one. `matchesWorkspaceAdmission`, `admitFollowupTx` and `checkWorkspaceAdmissionOwnerTx` now accept it through `laterAdmissionPolicy`. Central bindings keep the transferable policy.
  - The site's dispatch check now also calls `checkWorkspaceAdmissionOwnerTx`, as the central adapters do. A later run's admission is therefore honoured only once recorded, and only while that run is the session's active assignment.
  - Kikan-En's authority must map the new control action `site-followup`, as it maps the other site actions.

  Rationale: The machine still holds the workspace, and the daemon admits a command by workspace, base and epoch, not by assignment. The follow-up therefore needs only the central admission, under the same settlement rules a central follow-up obeys.
  Date: 2026-12-03

- Decision: A transfer of a workspace on a connected machine keeps the central fence proof.
  - The worker freezes the workspace centrally first (`beginTransferTx`). The machine's `FencedAndSettled` answer to `FenceOwner` is then a precondition for `retainFenceTx`, which still writes the central `shikigami.workspace-fence/1` proof once every effect there has settled. The machine's own proof is checked with `matchesFence` and is not stored.
  - A machine that is not connected answers `FenceUnresolved` before anything is frozen or enqueued, so the partition step can begin from an unchanged workspace.
  - A machine refusal of `MachineRevoked` answers `FenceUnresolved`; any other refusal answers `FenceConflict`.
  - The worker keeps one transfer route per site. A transfer acts for the session's coordinator, so the route does not depend on which agent's grant composed it. The fence command names that agent as its principal, which the machine's approvals must allow.
  - Another run's admission at a site carries `LocalHostFilesV1`, so `admitSuccessorTx` accepts it through `laterAdmissionPolicy`, as `admitFollowupTx` does. Kikan-En must map the new control action `site-successor`.

  Rationale: The handoff's consumers (`Objective.Ownership`, `establishOwner` and `successorWorkspaceTx`) already accept the central proof, so a connected machine's transfer needs no new stage. The machine's fence is what stops the former writer, because it refuses every later command below the new epoch.
  Date: 2026-12-03

- Decision: A partition successor allocates its new workspace lazily, on its first assignment, and the base must be the successor grant's approved base.
  - The plan had the reconcile transaction allocate the successor's binding, and provision it first when the successor's site is a machine. That would reserve a central binding the supervisor never materializes, or a machine workspace for an agent that has not been admitted yet.
  - Instead, the `PartitionProof` names `workspaceRefForRelocation session transfer`, the workspace of the origin `(session, relocationAssignment transfer)`. That origin is a UUIDv5 assignment ID no message carries. The successor's first assignment allocates it at its own grant's site through the ordinary fresh path: the supervisor's checkout, or the machine's `Provision`. Its later assignments resume it through `admitFollowupTx`, which accepts a relocated successor's workspace and finds the allocating assignment by its run (`startedAssignmentTx`).
  - The machine route checks that the explicit base is one of the repository's approved revisions. The successor's host then refuses unless it is the successor grant's own approved base. So every existing base check of a resumed workspace still holds, and an operator relocates only to a base the successor may use.
  - The proof's `pendingFence` is `providerReceiptFor "shikigami.workspace-site-pending-fence/1"` over the fence the site describes. The pack's main library sees only the SDK, which does not export `providerReceiptFor`.
  - Once a transfer has a recorded pending fence, the route answers the partition again even after the machine reconnects. The ownership provider re-asks the route and must get the same proof, and a machine fenced in place would answer a different one.
  - `resumeHandoff` waits for the former executions to end but not for their receipts when the handoff is relocated. A receipt from the superseded workspace is accounting only (ADR 0060), and the successor never writes there.
  - The pending fence reaches the machine in its next `Welcome`. The gateway does not yet send a live `Fence` frame for a fence recorded during a session. A relocation is recorded only while the machine is absent, so that frame matters only if the machine reconnects during the relocating transaction.

  Rationale: Allocation through the ordinary fresh path reuses the supervisor's checkout and the machine's provisioning sequence unchanged, and needs no new store state. `HandoffProof` encodes a settled handoff exactly as before, so stored objective commands and ownership receipts keep matching.
  Date: 2026-12-03

- Decision: The native relay cases move to plan 123's three-guest matrix, and this plan builds no `--machine-relay` mode.
  - Milestone 4 specified `relay-sever` and `partition-transfer` by cutting the daemon's network with `container network disconnect`. Apple `container` 1.5.0 has no such verb; plan 123 records the same finding. Detaching would mean stopping the guest, which is a restart, not a partition.
  - Plan 123's `run-machines-apple.sh` severs a machine with `iptables` inside the guests. Its cases already cover every case listed here:
    - case 1 covers `relay-edit`;
    - case 4 covers `relay-sever`;
    - case 5 covers `partition-transfer`, `pending-fence-first`, `stale-command-refused` and `late-receipt-accounting`;
    - case 7 covers `revoked`.
  - Building a second two-guest harness to the same end would duplicate its provisioning, enrollment and evidence handling.
  - This plan's evidence for those behaviors is therefore the PostgreSQL cases against the in-process fake daemon (`RelaySpec`, `WorkspaceTransferSpec`, `WorkerSessionHandoffSpec`). The native proof is plan 123's Milestone 4.
  - Milestone 4 of this plan is accepted on those cases, the packaging and the ADRs. Plan 123's start gate no longer waits for a native partition run here.

  Rationale: The specified mechanism does not exist, and the replacement is already planned under the child that qualifies IR-20. The user's priority is real use over qualification (MasterPlan 21, Decision Log, 2026-12-01).
  Date: 2026-12-03

- Decision: The central machine executables are packaged as three Nix attributes plus one combined attribute, and the worker is `kikan-shikigami-worker`. The cohort export now roots them.
  - Milestone 4 named a `shikigami-machine-worker` in `machine-distribution`. That distribution has no worker. The Kikan distribution's `kikan-shikigami-worker` already composes the machine pack with its authority and serves machine sites (Decision Log, 2026-12-02), so it is the attribute.
  - The plan said to leave `nix/qualification/cohort.json` unchanged. Since plan 121 the export roots the pack executables Linux qualification runs (`EXTRA_ROOTS` in `tools/qualification/export-cohort.py`), so the gateway's `warp-tls`, `tls-session-manager` and `crypto-token` must be in the lock for Nix to fetch them. The export was rerun with the three new roots. Every other package's version is unchanged, and `docs/dependency-cohort.md` records the change.
  - `nix/qualification-package.nix` takes `packExecutables`. These build outside the seven-package assertion, from the same frozen source, lock and dependency cache, and are wrapped with the core data directory as the stock worker is. `shikigami-machine-central` builds all three in one Cabal build, so a guest needs one closure.

  Rationale: These reuse the frozen cohort and dependency cache plan 121's daemon attribute uses. One closure for the central guest is what plan 123's harness copies.
  Date: 2026-12-03

## Outcomes & Retrospective

(To be filled during and after implementation.)


## Context and Orientation

Shikigami is a Cabal multi-package Haskell service. `shikigami-core` holds the kernel: domain types, PostgreSQL store adapters and the durable workflows. Since [ADR 0129](../adr/0129-the-kernel-owns-primitives-and-use-cases-ship-as-declarations-or-packs.md) the kernel's top-level namespaces are a closed list (the `kernel` section of `tools/style/module-ownership.json`), and `just kernel-fitness` fails on an unclassified one. Since [ADR 0133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md) every module of `shikigami-core` compiles in the private sublibrary `shikigami-core:internal`; the public main library re-exports a pinned list (`reexported-modules` in `shikigami-core/shikigami-core.cabal`, pinned by `api-baseline/goldens/exposed/shikigami-core.txt`). A new core module is listed under `library internal`, and also under the main library's `reexported-modules` when a sibling package imports it. `shikigami-workers` holds long-running loops and the supervised workspace adapters, `shikigami-agent` holds `shikigami-agent-run` and `shikigami-local`, and `shikigami-migrations` holds the append-only SQL migrations (`shikigami-migrations/sql-migrations/`, currently ending at `0055-repository-evidence-reads.sql`) and the `test-support` sublibrary that gives each test an isolated migrated database.

A *pack* is a Cabal package under `packs/` that contributes a `FlowPack` record (`shikigami-core/src/Shikigami/Flow/Pack.hs`) to a *distribution*, an executable composed from a list of packs. `packs/examples-distribution` builds `shikigami-examples-agent-run` and the admin command `shikigami-examples`; `packs/kikan-shikigami` builds one executable per role. A pack's main library may depend only on `shikigami-core:flow-sdk` and `shikigami-core:pack-sdk` (enforced by `shikigami-core/test/Shikigami/KernelBoundarySpec.hs`). The pack SDK is the module `Shikigami.Pack.Sdk` (`shikigami-core/src/Shikigami/Pack/Sdk.hs`) plus the modules the `pack-sdk` sublibrary re-exports, a list that must equal `kernel.sdkModules` in `tools/style/module-ownership.json`. Every exported name is pinned by `just api-baseline` (`api-baseline/surfaces.dhall`); an addition is a reviewed re-pin with `just api-baseline-pin <surface>`.

The machine code lives in the pack package `packs/machine-pack` (Cabal package `machine-pack`, module root `MachinePack`), created by [plan 119](119-enroll-machines-and-hold-outbound-daemon-sessions-with-revocable-identities.md) (EP-1). It follows the Kikan binding's layout and has four parts.

- **The main library** exports `machinePack :: FlowPack` and depends only on the SDKs, non-forbidden Hackage packages and the `protocol` sublibrary. It holds the admin verbs, the settings, the registry and command stores in `MachinePack.Store`, and, from this plan, `MachinePack.Site` with the remote adapters.
- **`machine-pack:protocol`** holds `MachinePack.Types`, `MachinePack.Protocol` and `MachinePack.Bounds`.
- **`machine-pack:gateway`** holds `MachinePack.Gateway` and, from this plan, `MachinePack.Relay`. It may depend on `shikigami-core`, `shikigami-migrations`, `shikigami-workers`, `warp`, `warp-tls` and `wai-websockets`.
- **`machine-pack:daemon`** holds the daemon's client, policy, ledger and host.

The executables live in the library-less package `packs/machine-distribution`. EP-1 adds `shikigami-machine-gateway`, `shikigami-machine` and `shikigami-machine-admin` (the admin command composed with `[machinePack]`). This plan adds `shikigami-machine-agent-run` in Milestone 3 and `shikigami-machine-worker` in Milestone 4. EP-1 also lists `machinePack` in `packs/kikan-shikigami/src-shared/Packs.hs`.

EP-1 supplies the following:

- **Values.** `MachineId`, `MachineName`, `MachineStatus = Offered | AwaitingApproval | Enrolled | Revoked`, `ContainmentProfile = SystemdCgroupV2 … | NoProcessProfile`, `ConnectionState`, `OperationClass`, `MachineRefusal` and `MachineCommandId`.
- **The wire.** `CommandEnvelope`, `CommandBinding` (with `base :: Maybe (WorkspaceCoordinate "git-object")` and `origin :: CommandOrigin`), `CommandOrigin = ToolDispatch {operationId, attemptId, claimOwner, generation} | SiteControl {operationId}`, `MachineOperation` (including `Provision !BaseSelector`), `ReceiptEnvelope`, `MachineOutcome` (including `Provisioned`, which carries the resolved commit and the instruction bundle) and `FenceEnvelope`.
- **Frames.** `Welcome`, `Command`, `Receipt`, `Ack`, `Fence` and `FenceApplied`.
- **Session and registry.** The session handler `MachineSessionHandler {onSessionOpened, onCommand, onFence, onAck}`, and the registry functions of `MachinePack.Store`, including `inspectMachineTx`, `revokeMachineTx` and `recordSessionOpenedTx`, which keeps one open session per machine.
- **The nine SDK re-exports of the wire types.** `Shikigami.Workspace.Value`, `Shikigami.WorkerSession.Transfer`, `Shikigami.Workspace.Provider`, `Shikigami.Workspace.Protocol`, `Shikigami.Workspace.GitTypes`, `Shikigami.Execution.Claim`, `Shikigami.Execution.AssignmentKey`, `Shikigami.Trust.LocalOperator.Approvals` (`RuleName`) and `Shikigami.Workspace.Instructions` (`InstructionBundle`, and with it `WorkspaceAdmission`), added to `pack-sdk`'s `reexported-modules` and `kernel.sdkModules` as plan 119 names them.
- **Roles.** The two `Role` constructors.

[Plan 120](120-enforce-local-machine-policy-over-typed-bound-commands-with-a-retained-ledger.md) (EP-2) supplies the daemon's admission over the machine's approvals file and its retained ledger. Admission check 5 refuses a `Provision` whose selector is neither the approvals entry's `base` text nor an exact commit, and any later command whose base differs from the commit recorded at provisioning. An exact commit is a partition successor's explicit base: admission accepts it, and the host provisions only if the commit is in the machine's object store and reachable from the entry's `base`, otherwise it answers `RefusedByMachine UnknownRepository`. [Plan 121](121-host-workspace-operations-on-the-machine-with-local-deadlines-and-retained-receipts.md) (EP-3) supplies `MachinePack.Host`. Its local-host backend comes first: it is built on `shikigami-core:local-host`, runs on macOS, serves provisioning, read, list, replace, Git and fence, and refuses processes. Its contained Linux backend comes later.

Terms used in this plan:

- A *workspace* is a private copy of a repository at an approved commit where an agent's edits happen. In a worker it is identified by a `WorkspaceBinding` (`shikigami-core/src/Shikigami/Workspace/Types.hs`): an allocated `WorkspaceId`, the `WorkspaceRequest` (run, optional session and assignment, root, principal, owner, owner epoch), a `WorkspaceRef` locator, `repository`, `base`, `policyRevision`, `storageRoot` and `source`. In the local-operator tier it is a run worktree with no binding row.
- An *owner epoch* is `StateRevision "worker-owner"`, the increasing number that says which owner may write. A *fence* is proof that an earlier epoch's writes and processes cannot continue.
- The *admission snapshot* is `WorkspaceAdmission` (`shikigami-core/src/Shikigami/Workspace/Instructions.hs`), frozen into the protected `ExecutionSnapshot.workspace` for the life of an execution. It fixes the workspace, binding digest, run, assignment, root, owner, epoch, instruction bundle and `filePolicy`.
- A *site* is where a workspace's files live: `CentralSite` (the host running the agent, today's only case) or a site served by a pack, such as `machines:mac-b`.
- A *machine* is a host enrolled through plan 119, running the *daemon* `shikigami-machine`, which connects outbound to the *gateway* `shikigami-machine-gateway`. The gateway holds a database credential; the daemon holds none.
- The *relay* is the central path that turns a tool dispatch into a bound command row, delivers it to the daemon, and records the daemon's receipt.
- A *receipt* is the machine's record of an operation's outcome. A *late receipt* arrives after the central adapter stopped waiting.
- An *uncertain attempt* is a dispatch whose effect may or may not have happened. The execution owner keeps its reservation and cursor and marks the attempt `AttemptUncertain`.
- A *partition* is a period during which a machine cannot reach the gateway.

The dispatch path. `Shikigami.Execution.Executor` dispatches a tool with a `DispatchContext` (`shikigami-core/src/Shikigami/Execution/Runner.hs`: `operation :: OperationContext`, `attemptId`, `owner :: ClaimOwner`, `generation :: StateRevision "execution-attempt"`) to a `DurableAdapter` (`shikigami-core/src/Shikigami/Capability/Provider.hs`: `descriptor`, `contracts`, `prepare :: ExecutionSnapshot -> DispatchContext -> ExecutionCoordinate "tool-name" -> IO (Either ExecutionError SomeTool)`). A `WorkspaceHost` (`shikigami-core/src/Shikigami/Workspace/Admission.hs`) pairs a `CapabilityRuntime` with `load :: SkillAssignment -> IO (Either ExecutionError WorkspaceAdmission)`, which builds the admission snapshot. If a prepared tool throws, the executor keeps the uncertain-effect reservation; its finalizer releases the runtime capacity permit (`Execution.Store.releaseCapacity`) while root usage stays held.

The two composition roots. `Shikigami.Workspace.ConfiguredHost` (`shikigami-workers/src/Shikigami/Workspace/ConfiguredHost.hs`) builds the worker's single `WorkspaceHost` from `WorkspaceSettings` (`shikigami-core/src/Shikigami/Workspace/Settings.hs`: `storageRoot`, `repositories :: [WorkspaceRepository]`, `grants :: [WorkspaceGrant]`, optional `process`). Its `resolve` finds the one `WorkspaceGrant` for an agent and principal and resolves the repository through the `WorkspaceCatalog`; its `select` refuses when a process block is configured and systemd is unavailable; the supervised adapters are `supervisedWorkspaceEditAdapter`, `workspaceExecAdapter`, `workspaceGitAdapter` and their transferred variants. `Shikigami.Agent.Trust.lightComposition` (`shikigami-agent/src/Shikigami/Agent/Trust.hs`) builds the `TierRuntime` of one `shikigami-agent-run` invocation. Under the local-operator tier its `resolveGranted` loads the approvals file, selects the repository (`selectRepository`), resolves a `LocalGrant` (`resolveGrant`: approvals-file entry, else stored confirmation under `grantDigest decl repository`, else an interactive confirmation), opens the run worktree (`openLocalRun`), and installs `localWorkspaceAdapters` with `localWorkspaceHost`. `shikigami-agent-run` itself (`shikigami-agent/src/Shikigami/Agent/Command/AgentRun.hs`, `runAgentRun :: [FlowPack] -> …`) receives the distribution's packs.

Receipt publication today. `publishProcessReceipt` (`shikigami-workers/src/Shikigami/Workspace/Supervisor.hs`) reads the registered process, checks routing identity, root, operation kind, tool name, scope digest, recovery class and fingerprint against the execution owner's retained operation (`Execution.inspectExecution`, `inspectOperation`), reads the actual attempt (`inspectExecutionAttempt`) and checks owner and generation, then by phase: `DispatchStarted` waits for expiry or calls `markExpiredExecutionAttemptUncertain`; `AttemptUncertain` calls `recordIndependentToolReceipt`, then `reconcileExecutionControlAttempt`, then `publishExecutionWake`; `AttemptSuperseded` and `AttemptCommitted` call `recordIndependentToolReceipt` and the wake. All of these are in `shikigami-core/src/Shikigami/Execution/Store.hs`.

Fencing today. `Shikigami.WorkerSession.Transfer` (`shikigami-core/src/Shikigami/WorkerSession/Transfer.hs`) defines `TransferIntent`, `FenceProof`, `FenceOutcome = FencedAndSettled !FenceProof | FenceUnresolved | FenceConflict | FenceUnavailable`, `WorkspaceProvider {reconcile, admitWrite}` and `OwnershipProvider {transfer :: TransferIntent -> FenceProof -> IO OwnershipOutcome}`. These read `FenceOutcome`:

- `shikigami-core/src/Shikigami/WorkerSession/Handoff.hs` (`reconcile`: only `FencedAndSettled` yields a proof),
- `shikigami-core/src/Shikigami/WorkerSession/Store.hs` (`retainTransferFence`: `FencedAndSettled` moves the stage to `TransferFenced`, anything else to `TransferUnresolved`),
- `shikigami-core/src/Shikigami/Objective/Ownership.hs` (the objective owner re-reconciles and accepts only `FencedAndSettled actual | actual == proof`),
- `shikigami-core/src/Shikigami/Workspace/Protocol.hs` (`RpcFenceResult !FenceOutcome`),
- `shikigami-core/src/Shikigami/Workspace/RpcClient.hs` (accepts `FencedAndSettled` with a matching proof or one of the three other constructors listed by name),
- `shikigami-core/src/Shikigami/Workspace/TransferClient.hs` (maps a reply to an outcome),
- `shikigami-workers/src/Shikigami/Workspace/Transfer.hs` (the supervised producer, `workspaceTransferProvider`),
- `MachinePack.Protocol`'s `Fenced !FenceOutcome` (plan 119) and the machine host's fence (plan 121),
- tests: `shikigami-core/test-postgres/Shikigami/{AdaptiveWorkflowSpec,ObjectiveCheckpointSpec,WorkerSessionHandoffSpec,WorkspaceTransferSpec}.hs`, `shikigami-workers/test/Shikigami/{WorkspaceRpcSpec,WorkspaceTransferSpec}.hs` and `tests/workspace/prototype/Continuing.hs`.

`docs/evidence/keiro-0.22/domain-declarations.json` also names it; it is historical evidence and is not edited.

Repository evidence. `shikigami-workers/src/Shikigami/Workers/Config.hs` `configuredEvidenceHost` merges the workspace settings' repository sources into the evidence settings (`mergeEvidenceSources` in `shikigami-core/src/Shikigami/Repository/Evidence/Settings.hs`) and reads Git objects from those central paths ([ADR 0134](../adr/0134-durable-flows-read-repository-evidence-at-an-admitted-commit.md)). `shikigami-agent-run` passes no evidence host.

Relevant decisions, each summarized where it matters below: [ADR 0011](../adr/0011-defaulted-agent-fields-preserve-journal-codec-compatibility.md) (a defaulted field is omitted when default and restored when absent; old bytes are tested); [ADR 0025](../adr/0025-capability-overlays-are-requests-for-additive-model-tools.md) (only exact registered durable adapters receive mutation authority); [ADR 0036](../adr/0036-external-agent-actions-require-fresh-exact-authorization.md) (fresh exact authorization immediately before the protected effect, here immediately before the command row is written; the authorizer is the composed authority of [ADR 0123](../adr/0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md) selected by trust tier per [ADR 0124](../adr/0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md)); [ADR 0054](../adr/0054-execution-attempts-own-dispatch-fences-and-generation-wakes.md) and [ADR 0055](../adr/0055-execution-drivers-rotate-around-accepted-work.md) (lease expiry never proves an effect stopped); [ADR 0060](../adr/0060-safe-recovery-spends-new-attempts-and-retains-independent-receipts.md) (independent receipts settle only the original attempt's accounting; identical repeats converge, conflicting ones refuse); [ADR 0063](../adr/0063-handoffs-establish-epochs-only-after-fences-and-versioned-owner-receipts.md) (no successor write before the former writer is fenced and settled); [ADR 0085](../adr/0085-attempt-fencing-retains-its-owner-token-and-generation-scope.md) (`ClaimOwner` and generation keep their scopes); [ADR 0101](../adr/0101-process-intent-decoding-preserves-launch-and-receipt-uncertainty.md) (a corrupt row refuses inside the transaction); [ADR 0102](../adr/0102-workspaces-have-allocated-identities-beside-stable-origin-locators.md) (allocated ids beside locators); [ADR 0109](../adr/0109-runtime-capacity-admission-shares-accepted-attempt-fences.md) (capacity permits and root holds are separate); [ADR 0125](../adr/0125-host-process-adapters-live-in-a-public-local-host-sublibrary.md) (the local-host sublibrary); [ADR 0126](../adr/0126-coding-agents-are-durable-workers-and-batch-qualification-is-tier-scoped.md) and [ADR 0127](../adr/0127-declared-tools-carry-their-authority-and-reach-each-host-through-one-decision.md) (coding agents and declared tools, both refused on a non-central site); [ADR 0133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md) (stable surfaces change only additively or with an ADR and compatibility path); [ADR 0135](../adr/0135-machine-daemons-ship-as-a-pack-behind-a-kernel-workspace-site-port.md) (the site port and the pack); [ADR 0136](../adr/0136-a-machine-local-policy-is-the-local-operator-approvals-file.md) (the machine's policy is its approvals file). Value rules follow [the domain scalar standard](mori://shinzui/keiro-runtime-patterns/docs/architecture-domain-newtypes-and-typeids) and [the record patterns](mori://shinzui/haskell-jitsurei/docs/core-record-patterns): private newtypes with checked parsers, closed sums, unprefixed strict fields under `DuplicateRecordFields`, explicit deriving strategies. No workflow body under `shikigami-core/src/Shikigami/Agent/` or `shikigami-core/src/Shikigami/Flow/` changes in this plan; if one ever must, follow [docs/workflow-versioning.md](../workflow-versioning.md).


## Plan of Work


### Milestone 1: The kernel workspace-site port

Scope: the kernel vocabulary for where a workspace lives, carried additively through grants, bindings and admission snapshots; the registration field on `FlowPack`; selection in both composition roots with its refusals; the new `FenceOutcome` constructor; and the SDK re-pins. At the end a test registration can serve a site in both roots, every refusal is observable in tests, and today's bindings encode to the same bytes. Nothing is relayed yet. Start condition: EP-1 Complete (the pack exists to register a site), although everything in this milestone except the pack's registration can be built and tested with a test registration first.

Add the module `shikigami-core/src/Shikigami/Workspace/Site.hs` (new; list it under `library internal`, under the main library's `reexported-modules`, and under `pack-sdk`'s `reexported-modules` and `kernel.sdkModules`):

```haskell
-- new
data WorkspaceSite = CentralSite | PackSite !SiteProvider !SiteTarget
  deriving stock (Eq, Ord, Show)

newtype SiteProvider = SiteProvider Text   -- private; 1-32 bytes of [a-z0-9-], no leading or trailing hyphen
newtype SiteTarget = SiteTarget Text       -- private; 1-64 bytes of [a-z0-9-]

parseSiteProvider :: Text -> Either SiteError SiteProvider
parseSiteTarget   :: Text -> Either SiteError SiteTarget
parseWorkspaceSite :: Text -> Either SiteError WorkspaceSite   -- "central" or "<provider>:<target>"
workspaceSiteText :: WorkspaceSite -> Text
siteProviderText :: SiteProvider -> Text
siteTargetText :: SiteTarget -> Text

-- JSON of PackSite: {"provider":"machines","target":"mac-b"}. CentralSite is
-- never written by a containing record; an absent "site" key decodes to it.

-- What a root tells a site provider about one run or one worker.
data SiteContext = SiteContext
  { root :: !SiteRoot,
    appEnv :: !AppEnv,
    settings :: !PackSettings,          -- the providing pack's validated settings
    authority :: !Authority,            -- the run's (local operator) or worker's composed authority
    record :: !ActionRecord,
    requested :: !(Set CapabilityId)    -- capabilities the grant allows this agent
  }

data SiteRoot
  = LocalOperatorRoot !LocalSiteRun     -- run id, agent, principal, LocalGrant, LocalRepository
  | WorkerRoot !WorkerSiteRun           -- directory handle, the WorkspaceGrant and its ResolvedRepository

data SiteHost = SiteHost
  { host :: !WorkspaceHost,             -- its CapabilityRuntime and its admission load
    adapters :: ![DurableAdapter],      -- the durable adapters installed in that runtime
    transfers :: !(Maybe WorkspaceProvider)   -- the site's transfer route: fence and write admission (Milestone 4)
  }

data WorkspaceSiteRegistration = WorkspaceSiteRegistration
  { provider :: !SiteProvider,
    hostFor :: !(SiteContext -> SiteTarget -> IO (Either Text SiteHost))
  }

data SiteRefusal
  = UnregisteredSiteProvider !SiteProvider
  | SiteHostRefused !SiteProvider !Text      -- the pack's bounded reason
  | DeclaredToolsOffCentralSite
  | CodingAgentOffCentralSite
  | RepositoryEvidenceOffCentralSite !RepositoryId
  deriving stock (Eq, Show)

renderSiteRefusal :: SiteRefusal -> Text

-- Nothing for CentralSite; refuses before anything is reserved.
selectSite :: [WorkspaceSiteRegistration] -> SiteContext -> WorkspaceSite -> IO (Either SiteRefusal (Maybe SiteHost))
```

`selectSite` refuses an unregistered provider itself. The pack's `hostFor` refuses a machine that is unknown or not `Enrolled`, and a `workspace.exec` capability in `requested` when the machine's profile is `NoProcessProfile`. Each root refuses declared tools and coding-agent workers on a non-central site before it calls `selectSite`, because it is the root that knows the declaration. `SiteHost.transfers` is the contract's transfer route: a fence for a machine-site workspace must reach the machine.

Grants, bindings and snapshots gain the site additively.

- `WorkspaceGrant` (`Settings.hs`) gains `site :: WorkspaceSite`. Write its `FromJSON` by hand, or give `WorkspaceSite` an `omittedField` of `CentralSite` under aeson's `allowOmittedFields`, keeping `rejectUnknownFields`, so an absent `site` decodes to `CentralSite`. `WorkspaceGrant` has no encoder today and gains none.
- `validateWorkspaceSettings` keeps every rule. The only new settings rule is that the site parses; whether a site serves processes is the pack's decision at selection, because only the pack knows the machine's profile.
- `WorkspaceBinding` (`Types.hs`) gains `site :: WorkspaceSite`. Replace its generic instances with hand-written ones that produce exactly today's keys and omit `site` when it is `CentralSite`; the decoder restores `CentralSite` when the key is absent. `workspaceBindingDigest` is unchanged, so a central binding keeps its digest.
- `Store.reserveWorkspaceTx` keeps its signature and calls a new `reserveSiteWorkspaceTx :: FilePath -> WorkspaceSite -> WorkspaceRequest -> ResolvedRepository -> Transaction (…)` with `CentralSite`; its stored-binding comparison then includes the site.
- `WorkspaceAdmission` (`Instructions.hs`) gains `site :: WorkspaceSite`, omitted on encoding when central (as `filePolicy` is omitted when `Nothing` today) and restored when absent. `matchesWorkspaceAdmission` additionally requires `admission.site == binding.site`.

Write the golden test first, before changing any type. Add `shikigami-core/test/Shikigami/WorkspaceSiteSpec.hs` (new) and fixtures `shikigami-core/test/fixtures/workspace-site/central-binding.json`, `central-binding.digest` and `central-admission.json`. Capture them from the current code: one representative binding and one admission, encoded with `Data.Aeson.encode`, and the binding's `workspaceBindingDigest`. After the change the test asserts four things: encoding the same values (now with `site = CentralSite`) yields byte-identical files, the digest is identical, decoding each fixture yields `CentralSite`, and a `PackSite` value round-trips with a `site` object present. This is the ADR 0011 proof that the durable wire changed only additively.

Add `workspaceSites :: ![WorkspaceSiteRegistration]` to `FlowPack` (`Flow/Pack.hs`), documented like its neighbors, and `workspaceSites = []` to every `FlowPack` record in the tree. These are in `shikigami-core/src/Shikigami/Flow/Builtin.hs`, `packs/flow-pack-examples/src/FlowPack/Examples.hs`, `packs/flow-pack-initiative/src/FlowPack/Initiative.hs`, `packs/flow-pack-practice-review/src/FlowPack/PracticeReview.hs`, `packs/flow-pack-watchdog/src/FlowPack/Watchdog.hs`, `packs/kikan-shikigami-binding/src/Kikan/Shikigami/Binding.hs` and `packs/kikan-shikigami/admin/Kikan/Shikigami/Stub.hs`; `cabal build all` finds any others. The contract records this as a `flow-sdk` re-pin. `machinePack` sets `workspaceSites = [machinesSite]` in Milestone 2.

Worker root. In `configuredWorkspaceHostFor`, take the composed registrations as a new argument (the worker passes `concatMap (.workspaceSites) packs` from `shikigami-workers/src/Shikigami/Workers/Command/Worker.hs`; the test and prototype callers pass `[]`). After `resolve` finds the grant, a grant whose `site` is not central goes through `selectSite` with a `WorkerRoot` context, and its refusal joins the existing `"workspace operator policy refused"` family with the bounded `renderSiteRefusal` text. No machine name, path or key appears in a log line. In this milestone a successful non-central selection still refuses with `SiteHostRefused provider "worker-side sites arrive in milestone 4"`. That exercises the refusal paths without installing adapters that do not exist yet. The central path is unchanged byte for byte.

Local-operator root. Thread the site through the tier:

- `RunSubject` (`shikigami-core/src/Shikigami/Trust/Runtime.hs`) gains `site :: WorkspaceSite`.
- `shikigami-agent-run` and `shikigami-local grant` gain `--site <provider>:<target>`, defaulting to `central`, parsed with `parseWorkspaceSite`. Both are in `shikigami-agent/src/Shikigami/Agent/Command.hs`.
- `lightComposition` takes the composed registrations. `runAgentRun` passes `concatMap (.workspaceSites) packs`; `shikigami-agent/src/Shikigami/Agent/Command/RunBehavior.hs` passes `[]`.
- `GrantRequest` and `LocalGrant` (`Grant.hs`) gain the site. `renderGrantRequest` adds a `site` line only when the site is not central, so today's confirmation text is unchanged.
- A new `grantDigestAt :: WorkspaceSite -> AgentDecl -> LocalRepository -> GrantDigest` equals today's `grantDigest` for `CentralSite`. For a pack site it adds the site text to the digested value under the same label. `grantDigest` stays as the central case.
- The stored grant's JSON gains `site` only when it is not central, and a stored grant without `site` decodes as central.
- `resolveGrant` and `confirmGrant` take the site. An approvals-file entry (`approvalFor`) is consulted only for `CentralSite`; for a pack site, only a stored or freshly confirmed grant at that site's digest counts. So a stored central grant never covers a machine site, and an unattended run with no grant at the site refuses with the existing `NoStoredGrant` message, extended to name the site and the `shikigami-local grant … --site …` command.

When the site is not central, `resolveGranted` does the following:

1. It refuses a declaration with declared tools (`decl.tools` not empty) or a `CodingAgent` behavior. These are `DeclaredToolsOffCentralSite` and `CodingAgentOffCentralSite`, checked before the grant is resolved and before anything is asked.
2. It resolves the grant at the site.
3. It does not call `openLocalRun`. It calls `selectSite` with a `LocalOperatorRoot` context and builds the `TierRuntime` from the returned `SiteHost`: `capabilities = host.capabilities`, `workspace = Just host`, coding agents and declared tools refusing, and `release = pure ()`.

A playbook step that names another repository is refused on a non-central site. The repository is still selected through the central approvals file. That only identifies it: nothing on the central host reads its working tree or objects.

Repository evidence. In `configuredEvidenceHost` (`Workers/Config.hs`), if an evidence policy names a repository that any workspace grant places on a non-central site, refuse to start with `renderSiteRefusal (RepositoryEvidenceOffCentralSite repository)`. Leave such repositories out of `sources`. This refuses before any run or reservation. It is simpler than a per-read check, and the configuration error surfaces at startup.

`FenceOutcome` gains `SupersededAcrossPartition !PartitionProof` in `Shikigami.WorkerSession.Transfer`:

```haskell
-- new
data PartitionProof = PartitionProof
  { format :: !(FormatVersion "workspace-partition"),
    workspace :: !WorkspaceRef,                      -- the superseded workspace
    operationId :: !OperationId,                     -- the transfer
    fingerprint :: !(WorkerCommitment "workspace-fence"),   -- transferFingerprint intent
    oldEpoch :: !(StateRevision "worker-owner"),
    newEpoch :: !(StateRevision "worker-owner"),
    pendingFence :: !ProviderReceipt,                -- names the machine_fences row
    explicitBase :: !(WorkspaceCoordinate "git-object"),
    successor :: !WorkspaceRef                       -- the successor's new workspace
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

matchesPartition :: TransferIntent -> PartitionProof -> Bool
```

The generic sum encoding of `FenceOutcome` keeps every existing constructor's bytes, so the change is additive. In this milestone every consumer listed in Context and Orientation handles the constructor explicitly and treats it as "not a settled fence":

- `Handoff.reconcile` returns no proof.
- `retainTransferFence` takes the `TransferUnresolved` branch.
- `Objective.Ownership` answers `ObjectiveUnresolved`.
- `RpcClient` keeps its list of accepted non-settled constructors unchanged, so a supervisor reply carrying the new constructor is refused as invalid. The supervisor never produces it.
- `TransferClient` needs no change.

Replace every wildcard match over `FenceOutcome` with explicit constructors, so the compiler finds any consumer added later. Milestone 4 gives the constructor its establishing meaning.

Pack-SDK and baseline. The contract assigns the SDK additions by owner. EP-1 adds nine re-exported modules: `Shikigami.Workspace.Value`, `Shikigami.WorkerSession.Transfer` (so `FenceOutcome`, `TransferIntent`, `WorkspaceProvider` and this plan's `PartitionProof` and `HandoffProof` reach packs through it), `Shikigami.Workspace.Provider`, `Shikigami.Workspace.Protocol`, `Shikigami.Workspace.GitTypes`, `Shikigami.Execution.Claim`, `Shikigami.Execution.AssignmentKey`, `Shikigami.Trust.LocalOperator.Approvals` and `Shikigami.Workspace.Instructions` (which carries `WorkspaceAdmission` and `InstructionBundle`). EP-4's own additions are exactly these:

1. The module `Shikigami.Workspace.Site` (new), added in this milestone to the `pack-sdk` sublibrary's `reexported-modules` and to `kernel.sdkModules`. It carries `WorkspaceSite (..)`, `SiteProvider`, `SiteTarget`, their parsers and printers, `SiteContext (..)`, `SiteRoot (..)`, `SiteHost (..)`, `WorkspaceSiteRegistration (..)`, `SiteRefusal (..)` and `selectSite`.
2. Names exported from the `Shikigami.Pack.Sdk` facade, added in this milestone, for the types a site host is built from: `WorkspaceHost (..)` (`Shikigami.Workspace.Admission`), `DurableAdapter (..)`, `DurableToolContract (..)` and `CapabilityRuntime (..)` (`Shikigami.Capability.Provider`), `DispatchContext (..)` (`Shikigami.Execution.Runner`), `ExecutionSnapshot` and `ExecutionError (..)`. Update the facade's golden export list `shikigami-core/test/golden/sdk/Shikigami.Pack.Sdk.txt`.
3. Three re-exported modules, added in Milestone 4 for the worker-side adapters: `Shikigami.Workspace.Store`, `Shikigami.Workspace.ProcessStore` and `Shikigami.Workspace.GitStore`, which are the contract's "workspace receipt stores". Each goes into `pack-sdk`'s `reexported-modules` and `kernel.sdkModules`.

Nothing else is added. In particular, `recordIndependentToolReceipt` is not added, because only the `gateway` sublibrary publishes and it depends on `shikigami-core` directly (Milestone 2). Re-pin `pack-sdk`, `flow-sdk` (the new `FlowPack.workspaceSites`), `core-exposed-modules`, `cli-shikigami-agent-run` and `cli-shikigami-local` (the new `--site` options) with `just api-baseline-pin <surface>`, each reviewed as additive. `just keiro-gate` must report no workflow-body change, because tool dispatch and admission snapshots are not step shapes in a declared workflow body and every stored value keeps decoding. If EP-1's wire-type additions have not landed when this milestone starts, add `Shikigami.WorkerSession.Transfer` here and tell EP-1.

Tests for this milestone:

- `WorkspaceSiteSpec` in `shikigami-core-test`: the golden case, parser bounds, a round trip of `PartitionProof`, and every old `FenceOutcome` encoding decoding unchanged.
- `ConfiguredHostSiteSpec` (new) in `shikigami-workers-test`, using a test registration: unregistered provider; the pack refusing (standing in for "not `Enrolled`" and "process on `NoProcessProfile`"); a central grant unchanged; and the evidence startup refusal.
- `LocalSiteSpec` (new) in `shikigami-agent-test`: the site line in the confirmation, the central digest unchanged, a central stored grant not covering a pack site, an approvals-file entry not covering a pack site, declared tools and coding agents refused, and a test registration's `SiteHost` installed as the run's runtime.


### Milestone 2: Commands, relay and settlement against an in-process fake daemon

Scope: the durable command row, convergence, delivery and redelivery, wakes, the local-operator root's site host and remote adapters, settlement of receipts and late receipts, and acknowledgement. At the end the MasterPlan's relay check passes against a fake daemon in the pack's PostgreSQL suite. Start condition: EP-1 Complete.

Migration. Run `just new-migration machine-commands` (never hard-code the number). The file creates three schema-qualified tables.

`shikigami.machine_commands` has these columns:

- `command_id text primary key`;
- `machine_id text not null references shikigami.machines`;
- `session_id text null`: the session the command was last delivered on;
- `origin_key text not null unique`: `dispatch/<operationId>/<attemptId>` for `ToolDispatch`, or `control/<operationId>` for `SiteControl`;
- `request_digest text not null`;
- `envelope jsonb not null`;
- `state text not null`, checked against the six states;
- `receipt jsonb null` and `refusal jsonb null`;
- `enqueued_at timestamptz not null`, then `delivered_at`, `settled_at` and `published_at`, each `timestamptz null`.

Three further columns are central-only and never sent to a machine:

- `workspace_resource`, derived from the envelope, for `supersedeCommandsTx`;
- `operation_class`, derived from the envelope, for EP-5's counts;
- `routing jsonb null`: the execution id, identity, input digest and next cursor that publication needs for a tool command. The supervisor keeps the same facts in `ProcessRecord.routing`.

It has two partial indexes: one on `(machine_id, enqueued_at)` where `state in ('queued', 'delivered')`, and one on `settled_at` where `published_at is null`.

`shikigami.machine_fences` has `workspace_resource text not null`, `machine_id text not null`, `fenced_below bigint not null`, `transfer_operation_id text not null`, `recorded_at timestamptz not null` and `applied_at timestamptz null`. It is `unique (workspace_resource, fenced_below)`, with a partial index on `machine_id` where `applied_at is null`.

`shikigami.machine_relocations` records the explicit base an operator supplies for a partition transfer through `machines relocate` (Milestone 4). It has `transfer_operation_id text primary key`, `base text not null` (a full commit id), `operator text not null` and `recorded_at timestamptz not null`. A second `machines relocate` for the same transfer with the same base converges, and with a different base is refused.

Milestone 4 writes the fence and relocation tables, but the contract places them in this migration so the schema arrives at once.

The store runs `pg_notify('shikigami_machine_commands', <machine id>)` when a command is enqueued, and `pg_notify('shikigami_machine_commands', 'settled:' || <command id>)` when one settles, each in the same transaction. Run `just migration-schema-isolation` after adding the migration.

Command store. Add to `MachinePack.Store` in the main library, through the SDK's `Store` and `Transaction`. Each function is a conditional transition on the current state:

```haskell
data CommandState
  = CommandQueued
  | CommandDelivered
  | CommandSettled
  | CommandRefused
  | CommandUnresolved
  | CommandSuperseded
  deriving stock (Eq, Show)
-- Stored as 'queued', 'delivered', 'settled', 'refused', 'unresolved', 'superseded'.
-- Transitions:
--   CommandQueued     -> CommandDelivered | CommandSuperseded | CommandRefused (machine refusal before admission)
--   CommandDelivered  -> CommandDelivered (redelivered on a later session) | CommandSettled | CommandRefused
--                        | CommandUnresolved | CommandSuperseded
--   CommandUnresolved -> CommandSettled | CommandRefused   (a later retained receipt)
--   CommandSuperseded keeps its state; a late receipt is stored in `receipt` for accounting only.
--   CommandSettled and CommandRefused are terminal. Nothing moves on time alone.

data EnqueueOutcome = Enqueued !CommandEnvelope | AlreadyEnqueued !CommandEnvelope

data CommandStoreError
  = CommandRequestConflict !MachineCommandId   -- same origin key, different request_digest
  | CommandRefusedFor !MachineRefusal          -- MachineRevoked for a revoked machine
  | CommandMachineUnknown
  | CommandNotDeliverable                      -- session is not the machine's current open session
  | CorruptCommandRow !Text                    -- ADR 0101: refused inside the transaction
  deriving stock (Eq, Show)

originKey :: CommandOrigin -> Text
requestDigest :: CommandBinding -> MachineOperation -> Text
-- versionedDigest "shikigami.machine-command-request/1" (binding, operation); excludes
-- commandId, deadline and issuedAt.

enqueueCommandTx      :: CommandEnvelope -> Maybe CommandRouting -> Transaction (Either CommandStoreError EnqueueOutcome)
deliverableCommandsTx :: MachineId -> CommandPage -> Transaction (Either CommandStoreError [CommandEnvelope])
markDeliveredTx       :: MachineSessionId -> MachineCommandId -> Transaction (Either CommandStoreError ())
settleCommandTx       :: ReceiptEnvelope -> Transaction (Either CommandStoreError SettleOutcome)
supersedeCommandsTx   :: WorkspaceRef -> StateRevision "worker-owner" -> Transaction (Either CommandStoreError Int)
recordPendingFenceTx  :: MachineId -> FenceEnvelope -> Transaction (Either CommandStoreError ())
markFenceAppliedTx    :: MachineId -> FenceEnvelope -> Transaction (Either CommandStoreError ())
-- Readers EP-4 also adds (EP-5 reuses them):
inspectCommandTx      :: MachineCommandId -> Transaction (Either CommandStoreError (Maybe CommandView))
pendingFencesTx       :: MachineId -> Transaction (Either CommandStoreError [FenceEnvelope])
unpublishedSettlementsTx :: CommandPage -> Transaction (Either CommandStoreError [MachineCommandId])
markPublishedTx       :: MachineCommandId -> Transaction (Either CommandStoreError ())
```

The `Command` prefix keeps every constructor distinct from `MachineOutcome` and `MachineFrame`, as the contract requires. Prose in this plan uses the short names: `Queued` means `CommandQueued`, and so on.

`CommandPage` is a checked page size from 1 to 64, default 16.

`enqueueCommandTx` converges on the origin key:

- A revoked machine refuses with `CommandRefusedFor MachineRevoked` and nothing changes; its retained rows stay readable.
- When no row has the key, the insert wins (`Enqueued`).
- When a row has the key and an equal `request_digest`, the call returns the stored envelope with its original command id, deadline and `issuedAt` (`AlreadyEnqueued`).
- A different digest is `CommandRequestConflict`.

So a redelivered dispatch converges even though it built a fresh envelope.

`deliverableCommandsTx` returns `Queued` and `Delivered` rows in `enqueued_at` order, never `Superseded`. `markDeliveredTx` succeeds only when the session is the machine's current open session, as recorded by `recordSessionOpenedTx`.

`settleCommandTx` checks the receipt's binding against the stored envelope's binding. A mismatch is refused and the row is left unchanged. An identical repeated receipt is `AlreadySettled`, so the gateway can acknowledge it again. A different receipt for a settled row is refused and logged, and the first is kept. A `RefusedByMachine` outcome moves the row to `Refused`, and an `Unresolved` outcome moves it to `Unresolved`.

Command origin. The contract requires every command to carry a `CommandOrigin`:

- **Tool commands** come from a `DispatchContext` and carry `ToolDispatch {operationId, attemptId, claimOwner, generation}`.
- **Control commands** are issued by the site host rather than by a tool: `Provision`, and in Milestone 4 `FenceOwner`, `AdmitWrite` and `Cleanup`. They carry `SiteControl {operationId}`. The operation id is deterministic:
  - `Provision` and `Cleanup` use `operationIdWithPrefix "machine-provision-"` or `"machine-cleanup-"` over the workspace resource.
  - `FenceOwner` uses `"machine-fence-"` over the transfer's operation id.
  - `AdmitWrite` uses `"machine-admit-"` over the write's operation id.
  So a retried control command converges on its origin key.

The machine resolves the base. The contract requires `Provision !BaseSelector`, with `base = Nothing` in its binding. `Provisioned` returns the resolved commit and the instruction bundle, and no other command for a workspace is issued until its `Provisioned` receipt has settled. The site host therefore provisions in its `load`, before it returns an admission:

1. Compute the workspace locator. In the local-operator root it is `WorkspaceRef "shikigami.machines/1" <suffix>`, with a suffix minted once per run and retained in the run's action record so a resumed run finds it. In the worker root (Milestone 4) it is the locator `reserveSiteWorkspaceTx` would assign: `workspaceRefForKey` of the run or assignment origin.
2. Enqueue `Provision selector` as a `SiteControl` command. Its `bindingDigest` is a *provisioning digest*, `versionedDigest "shikigami.machine-provision/1"` over site, workspace locator, repository, selector and owner request. The selector is:
   - in the local-operator root, the central approvals entry's base text (`LocalRepository.base`, `HEAD` by default);
   - in the worker root, the grant's `base`, or else the repository's `defaultRevision`, as text;
   - for a partition successor on a machine site (Milestone 4), the explicit base as an exact commit.
   The machine's admission (EP-2, check 5) refuses a selector that is neither its own approvals entry's `base` text nor an exact commit. So the operator writes the same base text in both files, and the default `HEAD` matches. An exact commit is provisioned only if it is in the machine's object store and reachable from the entry's `base`.
3. Wait, as a tool does (below), for the command to settle.
   - `Provisioned commit bundle` continues.
   - `RefusedByMachine r` makes `load` return `ExecutionPolicyRefused` with the refusal's constructor name.
   - If `waitSeconds` expires, `load` returns `ExecutionPolicyRefused "machine <name> did not provision in time"`. Nothing central has been reserved yet. The queued `Provision` stays queued and converges on its origin key the next time the run is admitted or resumed. A worktree provisioned on the machine with no admitted run is reclaimed by `Cleanup`.
4. Record the commit centrally.
   - In the worker root, `reserveSiteWorkspaceTx` reserves the binding with `ResolvedRepository` at the returned commit. So `WorkspaceBinding.base` is the commit, and `workspaceBindingDigest` covers it exactly as it covers a central binding's base, along with the non-default `site`. The commit must also be one of the repository's approved `revisions` in `WorkspaceSettings`, and the bundle's digest must equal that revision's `instructionDigest`, the check `ConfiguredHost.targetPolicy` already makes for central bindings. Otherwise `load` refuses.
   - In the local-operator root there is no binding row. The admission's `bindingDigest` is `versionedDigest "shikigami.machine-binding/1"` over site, repository, commit, workspace locator and run. The action record gains one `machine.provisioned` entry naming the machine, the locator and the commit.
5. Build the admission snapshot from the receipt. Its `instructions` is the `Provisioned` bundle, whose repository and base must equal the binding's; otherwise `load` refuses. It has `epoch = initialRevision` in the local-operator root, `filePolicy = Just LocalHostFilesV1` there (the supervised policy in the worker root), and `site = PackSite machines <target>`. `FileReceipt.instructionDigest` in later edit receipts is this bundle's digest.

Every later command of that workspace carries `base = Just commit` and the binding digest from step 4.

Relay. Add `packs/machine-pack/gateway/MachinePack/Relay.hs` (new, in the `gateway` sublibrary):

```haskell
publishMachineReceipt :: AppEnv -> MachineCommandId -> IO (Either RelayError Publication)
```

Settlement reuses the workers' checks and never duplicates them, as the contract requires. Extract the part of `publishProcessReceipt` that follows its supervisor-specific record handling into a new module, `shikigami-workers/src/Shikigami/Workspace/Publication.hs`:

```haskell
data ToolRouting -- execution id, identity, root, operation id, input digest, next cursor, tool binding names
data Publication = AwaitingExecutionExpiry | ReceiptPublished | AccountingOnly
publishToolResult :: AppEnv -> ToolRouting -> Attempt.AttemptClaim -> Either ToolError ToolResultValue -> IO (Either PublicationError Publication)
```

`publishToolResult` makes the existing checks:

- the routing's identity and root against the execution;
- the operation's kind, tool name, scope digest, recovery class and input digest;
- the actual attempt's owner, generation and absence of a call.

Then it acts by phase:

- `DispatchStarted`, not yet expired: `AwaitingExecutionExpiry`.
- `DispatchStarted`, expired: `markExpiredExecutionAttemptUncertain`, then repeat.
- `AttemptUncertain`: `recordIndependentToolReceipt`, then `reconcileExecutionControlAttempt`, then `publishExecutionWake`.
- `AttemptSuperseded` or `AttemptCommitted`: `recordIndependentToolReceipt` and the wake. This is `AccountingOnly`.

`publishProcessReceipt`, `publishFileReceipt` and `publishGitReceipt` are refactored to call it after their record-specific reads. Their suites (`WorkspaceSupervisorSpec`, `WorkspaceFileProviderSpec`, `WorkspaceGitProviderSpec`) must pass with unchanged case counts.

`publishMachineReceipt` reads the settled command and its `routing`, then calls `publishToolResult` with the receipt mapped to a tool result. It ends with `markPublishedTx`. A control command has no execution attempt, so publishing it only marks it published. The `gateway` sublibrary depends on `shikigami-core` and `shikigami-workers` directly. The Execution-store functions and `publishToolResult` therefore need no pack-SDK addition. The contract's SDK list names `recordIndependentToolReceipt`; EP-4 adds it to `Shikigami.Pack.Sdk` only if a main-library consumer appears, and none is planned.

The site of the local-operator root. Add `packs/machine-pack/src/MachinePack/Site.hs` (new, main library). It provides `machinesSite :: WorkspaceSiteRegistration` (provider `machines`), and `machinePack` sets `workspaceSites = [machinesSite]`. It also holds the pure envelope builder:

```haskell
commandFor :: SiteBinding -> CommandOrigin -> MachineOperation -> UTCTime -> NominalDiffTime -> MachineCommandId -> CommandEnvelope
-- SiteBinding: machine, workspace, bindingDigest, repository, base, assignment, principal, owner, epoch;
-- deadline = issuedAt + commandSeconds.
```

 For a `LocalOperatorRoot`, `hostFor` works in this order:

1. Read the machine with `inspectMachineTx`, and refuse unless it is `Enrolled`.
2. Refuse `workspace.exec` in `requested` when the profile is `NoProcessProfile`.
3. Build a `SiteHost` whose descriptors are the pack's own, at capability revision `machine-1`:
   - `workspace.read` with `read` and `glob`. `glob` sends `ListFiles` and filters centrally; `grep` is not offered on a machine site in this delivery.
   - `workspace.edit` with `read` and `replace`.
   - `workspace.git` with `status`, `diff` and `commit`.
   The tool descriptions and input schemas follow the local-host tools of `shikigami-core/local-host/Shikigami/Workspace/Local/Adapters.hs`, so an agent behaves the same at either site. Its `load` is the provisioning sequence above, and its `transfers` is `Nothing` in this root.

Each adapter's `prepare` refuses a snapshot whose admitted site is not exactly its own. This is the same guard `prepareWith` applies with the provider and file policy. A prepared tool works like this:

1. Ask the run's authority for the call (`invokeToolAction capability "machine-1" tool`), as the local tools do.
2. Build the envelope with `commandFor`, using `ToolDispatch` from the `DispatchContext` and `base = Just commit`, then call `enqueueCommandTx` with its routing. Whether the command is new or converged, wait on the returned command id. The authority decision comes immediately before the row is written, which satisfies ADR 0036.
3. Wait up to `waitSeconds` for the row to reach `Settled`, `Refused` or `Unresolved`. The wait is woken by `LISTEN shikigami_machine_commands` on a dedicated connection through `hasql-notifications` (`Hasql.Notifications.listen` and `waitForNotifications`; 0.2.5.0 is already in the cohort, and it is a non-forbidden Hackage dependency). It re-reads the row every `adapter_fallback_seconds` (default 2) when no notification arrives.

The outcomes:

- `Settled` returns the receipt as the tool's output, in the same JSON shape the local tool returns, and appends one action-record entry. The entry names the machine, the command id and the outcome constructor, never file content.
- `Refused` returns a tool failure that carries only the `MachineRefusal` constructor name.
- `Unresolved` and a timeout throw. The executor then keeps the uncertain-effect reservation, and its finalizer releases the capacity permit (ADR 0109).

The contract's `machines.relay.*` pack settings are four `PackSetting`s of `machinePack`, declared in `MachinePack.Setting` beside EP-1's two:

- `machines.relay.wait_seconds` (1 to 3600, default 120): how long a remote adapter, or `load` waiting for `Provisioned`, waits for a receipt;
- `machines.relay.command_seconds` (1 to 86400, default 900): the command deadline after `issuedAt`;
- `machines.relay.gateway_fallback_seconds` (5 to 60, default 5): the gateway's delivery and publication fallback;
- `machines.relay.adapter_fallback_seconds` (2 to 60, default 2): the adapter's fallback re-read.

The two fallback minimums are the contract's bounds, so no loop polls faster. Both the gateway and the run read them, because each role's pack settings are the composed packs' settings. The main library needs no SDK names beyond Milestone 1's additions and EP-1's wire-type modules.

Gateway. Extend `MachinePack.Gateway`'s session loop:

- **Delivery.** Each gateway instance holds one `LISTEN shikigami_machine_commands` connection. On a notification naming a connected machine, or every `gateway_fallback_seconds` (default 5), it runs one `deliverableCommandsTx` per connected machine. It sends each envelope as a `Command` frame and calls `markDeliveredTx` with the session. When a page is full it runs again at once.
- **Redelivery.** On every new session, after `Welcome` and its fences, it sends that machine's unsettled commands, `Queued` and `Delivered`, in enqueue order. The daemon converges through its ledger: a known command with a receipt resends the receipt, a known command without one is ignored, and an unknown command is admitted.
- **Receipts.** On a `Receipt` frame it first refuses any outcome `Fenced (SupersededAcrossPartition _)`, which only the central runtime constructs. It does not acknowledge such a receipt and logs `machine.relay.forged_partition`. Otherwise it runs `settleCommandTx` and, after that commits, sends `Ack`. An `AlreadySettled` result is acknowledged again. A refused receipt is logged by event name and not acknowledged, so the daemon keeps it.
- **Publication.** A `recover` loop pages `unpublishedSettlementsTx` on the same wake, with a 5-second fallback, and calls `publishMachineReceipt`. This settles late receipts once, including after a central restart between settlement and publication.

`Welcome` carries `pendingFencesTx` for the machine; it is empty until Milestone 4 writes fences. The log events are `machine.relay.enqueued`, `machine.relay.delivered`, `machine.relay.settled`, `machine.relay.refused` and `machine.relay.published`, and they carry the machine name and command id only.

The relay check. Add `packs/machine-pack/test/MachinePack/RelaySpec.hs` (new) to the pack's test suite, `machine-pack-test`. The suite may depend on the `gateway` sublibrary and on `shikigami-migrations:test-support`, which gives it an isolated migrated database. An in-process fake daemon implements `MachineSessionHandler` over a loopback session with the gateway loop. It answers `Provision` with `Provisioned` (a fixed commit and a one-file bundle), and `ReplaceFile`, `ReadFile`, `ListFiles`, `GitStatus` and `GitCommit` with canned receipts. It keeps a call counter and a ledger map, as EP-2's ledger would. The cases are:

- `provisionFirst`: the admission's bundle and base come from `Provisioned`. No other command is enqueued before `Provisioned` settles. A refused `Provision` refuses `load` with nothing reserved.
- `settlesOnce`: one `replace` gives one command row, one fake call and one tool result.
- `redeliveryConverges`: a second dispatch with the same origin and a fresh envelope returns `AlreadyEnqueued` with the original id, deadline and `issuedAt`, and the fake sees one call. A different operation under the same origin is `CommandRequestConflict`.
- `lostCommandFrame`: the socket is dropped after `markDeliveredTx` and before the fake records the command. On reconnection the `Delivered` command is re-sent and settles once.
- `lostAck`: the `Ack` is dropped and the fake resends the receipt on the next session. The row is unchanged and the receipt is acknowledged again.
- `forgedPartition`: a fake receipt with `Fenced (SupersededAcrossPartition _)` is refused and not acknowledged.
- `absence`: with the fake disconnected, the adapter's wait expires and it throws. The row is `Queued`, the attempt becomes uncertain with one pending receipt, and nothing is failed. After reconnection the receipt settles and `publishMachineReceipt` records it once through `recordIndependentToolReceipt`.
- `centralRestart`: the `recover` loop is stopped between `settleCommandTx` and publication, then restarted. There is one independent receipt and one wake.
- `revoked`: after `revokeMachineTx`, a new enqueue and a retry are refused with `MachineRevoked`, and the earlier unresolved row is still readable through `inspectCommandTx`.
- `notEnrolled` and `processOnNoProfile`: `hostFor` refuses before any row exists.
- `wakeBounds`: with notifications suppressed, delivery still happens within 5 seconds and the adapter still observes settlement within 2 seconds. Over 30 seconds of idle time, the test asserts at most one delivery query per connected machine per 5 seconds.

When these pass, check off the relay check in the MasterPlan's Progress.


### Milestone 3: Real-use gate

Scope: one real declared agent, run under the local-operator tier by `shikigami-machine-agent-run` (the `shikigami-agent-run` role composed with `machinePack`), on the operator's Mac, completes an edit and a commit in a workspace on a second real Mac through the daemon, and the commit exists only there. This is the first time anyone uses the initiative for real, and it comes before the contained backend, the partition matrix and EP-5 by the user's decision of 2026-12-01. Start condition: Milestones 1 and 2 accepted, and plan 121's local-host backend milestone accepted (the daemon serves `Provision`, `ReadFile`, `ListFiles`, `ReplaceFile`, `GitStatus`, `GitDiff` and `GitCommit` on macOS). The only new code is the executable. Add `shikigami-machine-agent-run` to `packs/machine-distribution/machine-distribution.cabal`; its `Main` is `runRole (agentRunRoleInfoWith [machinePack])`, as `packs/examples-distribution/app/agent-run/Main.hs` does with its own pack. Defects the gate finds are fixed in the milestone that owns the code, and their tests are added there.

Two Macs are involved: `mac-a`, the operator's Mac, which runs PostgreSQL, the gateway and `shikigami-machine-agent-run`; and `mac-b`, which runs only the daemon `shikigami-machine`. Both have a checkout of the same repository, which this section calls `mori://shinzui/<repo>`. Choose a small repository you own. The base is resolved on `mac-b`: `Provision` carries the selector text, and `mac-b`'s approvals entry must name the same text as `mac-a`'s. Both default to `HEAD`, so leave `base` unset in both files. Make sure `mac-a` will not fetch from `mac-b` during the test. The commands, verbs, options and settings below are plan 119's (`docs/operations/machines.md` describes the same steps) and plan 120's.

The daemon refuses to start when any key it forbids is supplied: `database.connection_string`, any `kafka.*` key and any `credentials.providers.*` key. The variables that map to these keys are `PG_CONNECTION_STRING`, the seven `SHIKIGAMI_KAFKA_*` variables and `ANTHROPIC_API_KEY`, `OPENAI_API_KEY` and `TYPESAFE_API_KEY` (`kernelEnvironmentBindings` in `shikigami-core/src/Shikigami/App/Config.hs`). The development shell exports `PG_CONNECTION_STRING`. So every daemon command below runs in a shell outside `nix develop`, after an `unset` of all eleven variables.

On `mac-a`, inside `nix develop` in the Shikigami checkout, prepare the database and binaries and create the gateway certificate. The development shell exports `PG_CONNECTION_STRING`, which the gateway and the agent run need. On macOS the system `openssl` is LibreSSL, so use OpenSSL 3 through `nix shell nixpkgs#openssl`. The certificate's subject names are not checked, because the daemon pins the fingerprint; name `mac-a` in them anyway.

```bash
cd ~/Keikaku/bokuno/shikigami
just create-database        # creates the database if missing and runs every migration, including EP-1's and EP-4's
cabal install --installdir ~/.local/bin machine-distribution:exe:shikigami-machine-admin \
  machine-distribution:exe:shikigami-machine-agent-run machine-distribution:exe:shikigami-machine-gateway \
  shikigami-agent:exe:shikigami-local
mkdir -p ~/.config/shikigami/gateway && cd ~/.config/shikigami/gateway
nix shell nixpkgs#openssl --command sh -c '
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout gateway.key -out gateway.crt -days 825 \
    -subj "/CN=shikigami-machine-gateway" -addext "subjectAltName=DNS:mac-a.local"
  chmod 600 gateway.key
  openssl x509 -in gateway.crt -outform DER | openssl dgst -sha256 -r | cut -d" " -f1'
# prints the 64-character gateway fingerprint; carry it to mac-b
export SHIKIGAMI_MACHINES_GATEWAY='{"bind":"0.0.0.0","port":8443,"certificate":"'"$HOME"'/.config/shikigami/gateway/gateway.crt","privateKey":"'"$HOME"'/.config/shikigami/gateway/gateway.key"}'
shikigami-machine-gateway &   # stays running; heartbeatSeconds and maxSessions take their defaults (30, 256)
shikigami-machine-admin machines offer --name mac-b --json
# prints {"machine":"mac-b","machineId":…,"offerId":…,"code":…,"expiresAt":…}; the code is printed only here
```

Carry the gateway fingerprint, the offer id and the code to `mac-b` by hand, and do not paste the code into a shared channel. The offer expires after 15 minutes unless `--expires-minutes` says otherwise.

`mac-a` also needs the central approvals file, `~/.config/shikigami/local-operator.dhall`, to list the repository, because `shikigami-agent-run` selects the repository through it. It needs no agent entry: an approvals-file entry covers only the central site, and the machine-site grant comes from `shikigami-local grant --site` below.

```dhall
-- ~/.config/shikigami/local-operator.dhall on mac-a
let L = ~/Keikaku/bokuno/shikigami/schema/LocalOperator.dhall

in  L.Approvals::{
    , repositories = [ L.Repository::{ identity = "mori://shinzui/<repo>" } ]
    }
```

On `mac-b`, build the daemon from a clone of Shikigami at the same commit as `mac-a`'s checkout. Distributions have no Nix package for macOS, so build with Cabal inside the development shell, then leave it:

```bash
git clone <shikigami remote> ~/src/shikigami && cd ~/src/shikigami && git checkout <mac-a's commit>
nix develop --command cabal install --installdir ~/.local/bin machine-distribution:exe:shikigami-machine
```

Still on `mac-b`, write the approvals file. This is the machine's policy (ADR 0136); the `machine` section uses plan 120's names. Its location is given to the daemon by the `approvals` field of `machines.daemon`; use the default local-operator location. `source` names `mac-b`'s checkout explicitly, so the daemon does not need a Mori registry on `mac-b`. `L.Machine::{ containment = L.Containment.NoProcessTools }` takes plan 120's default ceilings: `concurrentCommands = 2`, `processSeconds = 600`, `outputBytes = 262144` and `diskBytes = 10737418240`, all inside plan 120's ranges. No process command is ever admitted under `NoProcessTools`.

```dhall
-- ~/.config/shikigami/local-operator.dhall on mac-b
let L = ~/src/shikigami/schema/LocalOperator.dhall

in  L.Approvals::{
    , repositories =
      [ L.Repository::{ identity = "mori://shinzui/<repo>", source = Some "/Users/<you>/src/<repo>" } ]
    , agents =
      [ L.AgentApproval::{
        , agent = "machine-editor"
        , repository = "mori://shinzui/<repo>"
        , capabilities = [ "workspace.read", "workspace.edit", "workspace.git" ]
        }
      ]
    , machine = Some L.Machine::{ containment = L.Containment.NoProcessTools }
    }
```

Then, in a new terminal outside `nix develop`, unset the forbidden variables, configure the daemon and enroll. The code is read from standard input, so it never appears in a process listing. `enroll` prints the machine key's fingerprint and exits 0.

```bash
unset PG_CONNECTION_STRING ANTHROPIC_API_KEY OPENAI_API_KEY TYPESAFE_API_KEY SHIKIGAMI_KAFKA_BROKER SHIKIGAMI_KAFKA_ACTIVITY_TOPIC SHIKIGAMI_KAFKA_EVENTS_TOPIC SHIKIGAMI_KAFKA_STREAM_GROUP SHIKIGAMI_KAFKA_EVENTS_GROUP SHIKIGAMI_KAFKA_INCLUDE_AGENT_ACTORS SHIKIGAMI_KAFKA_DEAD_LETTER_QUEUE
export SHIKIGAMI_MACHINES_DAEMON='{"stateDirectory":"'"$HOME"'/.local/state/shikigami-machine","approvals":"'"$HOME"'/.config/shikigami/local-operator.dhall","gatewayHost":"mac-a.local","gatewayPort":8443,"gatewayFingerprint":"<gateway fingerprint>"}'
shikigami-machine --check-config ; echo "exit $?"          # expect exit 0; exit 4 names a forbidden or missing key
printf '%s' '<code>' | shikigami-machine enroll --offer <offer-id>
```

On `mac-a`, compare the printed machine-key fingerprint with the one `mac-b`'s owner reads out, then approve it. `--operator` is a label recorded on the enrollment.

```bash
shikigami-machine-admin machines approve mac-b --fingerprint <machine key fingerprint> --operator <your name> --json
# prints the enrolled record with "status":"enrolled"
```

On `mac-b`, in the same terminal, start the daemon. It stays in the foreground and logs `machine.session.welcome`.

```bash
shikigami-machine run
```

On `mac-a`, write the declaration, confirm the grant at the site, and run:

```bash
mkdir -p ~/shikigami-real-use
cat > ~/shikigami-real-use/machine-editor.dhall <<'EOF'
let A = ~/Keikaku/bokuno/shikigami/schema/Agent.dhall
in  A.Agent::{
    , name = "machine-editor"
    , behavior = A.Behavior.Skill { path = "agents/skills/local-maintainer" }
    , trigger = A.Trigger.Event { eventType = "local.maintenance.requested" }
    , identity = Some { principal = "principal_machine_editor" }
    , capabilityOverlays = [ "workspace.read", "workspace.edit", "workspace.git" ]
    }
EOF
shikigami-local grant ~/shikigami-real-use/machine-editor.dhall --in mori://shinzui/<repo> --site machines:mac-b
shikigami-machine-agent-run --set trust.tier=local-operator \
  --set behavior.provider=openai --set behavior.model=gpt-5.4-mini \
  --agent ~/shikigami-real-use/machine-editor.dhall --workspace mori://shinzui/<repo> --site machines:mac-b \
  --payload '{"task":"Append the line `real-use gate 2026` to NOTES.md (create it if missing) and commit with the message `docs: real-use gate`."}'
```

`behavior.provider` defaults to the stub, which edits nothing. Name a real provider: OpenAI as shown, with `OPENAI_API_KEY` set in `mac-a`'s shell, or `anthropic` with `ANTHROPIC_API_KEY` and an Anthropic model. `shikigami-local grant` asks for confirmation on a terminal, so run it interactively. The confirmation shows the same request as a central grant plus a `site machines:mac-b` line. Running the same `shikigami-machine-agent-run` command with `--no-confirm` and without the `shikigami-local grant` step must refuse before any model call with a message naming the site. That shows a central grant does not cover the machine.

Observable evidence, recorded in this plan's Artifacts when the gate passes:

1. The run prints its reply and a final line naming the commit and the site. Its `machine.provisioned` record entry names the commit `HEAD` resolved to on `mac-b`. On `mac-b`, `git -C <mac-b checkout> log -1 --format='%H %s' <run branch>` shows that commit with the subject `docs: real-use gate`, and its `NOTES.md` contains the line.
2. On `mac-a`, `git -C <mac-a checkout> cat-file -e <commit>` exits nonzero: the commit is only on `mac-b`.
3. `psql "$PG_CONNECTION_STRING" -c "select operation_class, state, count(*) from shikigami.machine_commands group by 1, 2"`, run inside `nix develop` on `mac-a`, shows only `settled` rows: one provision (`provision` class), reads, replace, Git status and commit. The provision row settled before any other row was enqueued (compare `enqueued_at` with the provision's `settled_at`). No row is `queued`, `delivered` or `unresolved`.
4. `shikigami-local ledger --run <workflow-id>` shows one `authority.decided` entry per tool call, all approved, and one machine entry per command, naming the command id and outcome constructor and never file content.
5. On `mac-b`, the daemon's log shows each command admitted (`machine.command.admitted`), and its ledger under `~/.local/state/shikigami-machine` holds one acknowledged receipt per command.

A failure at any step is a defect to fix before the gate is checked off, not a reason to weaken the gate.


### Milestone 4: Supervised placement, partition and revocation against the contained daemon

Scope: the worker-side site path through the new `shikigami-machine-worker` executable (add it to `packs/machine-distribution` as `runRole (workerRoleInfoWith [machinePack])`; the Kikan distribution's worker, whose `Packs.hs` EP-1 extended, exercises the same path), fencing a connected machine, the partition transfer, pending fences in `Welcome`, late receipts, revocation, and the `aarch64-linux` Nix attributes for the gateway, worker and admin executables, qualified against plan 121's contained daemon in Linux Apple containers. Start condition: plan 121 Complete. EP-4 is not Complete before this milestone passes.

Worker-side site. `MachinePack.Site.hostFor` handles a `WorkerRoot`:

- Its `load` is Milestone 2's provisioning sequence. It sends `Provision`, waits for `Provisioned`, checks the commit against the repository's approved revisions and the bundle digest against that revision's `instructionDigest`, and only then reserves the binding with `reserveSiteWorkspaceTx` at that commit. So the binding row carries the site and the machine-resolved base.
- Its adapters reserve exactly as the supervised ones do before enqueueing: `Workspace.Store.reserveWorkspaceEffectTx`, `ProcessStore.reserveAdmittedProcessTx` and `GitStore.reserveAdmittedGitTx`, each under fresh exact authorization through the worker's composed authority.
- Settlement, in the `gateway` sublibrary, records the receipt through the owning store in the same transaction as `settleCommandTx`: `Store.recordWorkspaceReceiptTx`, `ProcessStore.recordProcessReceiptTx` after `Protocol.validView`, and `GitStore.recordGitAppliedTx` or `markGitUnresolvedTx`. It then publishes through `publishFileReceipt`, `publishGitReceipt` or the extracted `publishToolResult`, which read those rows; it never repeats their checks.
- The process adapter is installed only when the machine's profile is `SystemdCgroupV2`.
- `Integrate` is sent only when the integration workspace and every worker binding it names share one machine. Otherwise it is refused before anything is reserved.

The adapters run in the main library, so this milestone makes EP-4's third SDK addition (Milestone 1 lists all three): re-export `Shikigami.Workspace.Store`, `Shikigami.Workspace.ProcessStore` and `Shikigami.Workspace.GitStore` through `pack-sdk`, with their `kernel.sdkModules` entries, and re-pin `pack-sdk` as a reviewed addition. These are the contract's "workspace receipt stores".

In `ConfiguredHost`, a successful non-central selection now installs the site's adapters, at their own revision `machine-1`, beside the central ones, and delegates `load` for that grant to the site's host. Each site adapter refuses a snapshot whose admitted site is not its own, so the two never mix. The transfer services become a router: `reconcile` and `admitWrite` read the binding by `WorkspaceRef` and send a non-central binding to its `SiteHost.transfers`, and a central one to the supervisor client.

Connected fence. When the machine has an open session, `transfers.reconcile` sends `FenceOwner intent` as a control command. The outcome `Fenced (FencedAndSettled proof)` is retained through `TransferStore.retainFenceTx` and returned. ADR 0063 applies unchanged.

Partition transfer. When the machine has no open session, `reconcile` first looks for an explicit base for `intent.operationId`. The contract requires the operator to supply it through the pack admin verb `machines relocate --transfer <operation-id> --base <git-object> --json`, which records it in a `shikigami.machine_relocations` row. That table is created by Milestone 2's migration, as the contract requires. Without a base the outcome is `FenceUnresolved` and nothing changes; `resumeHandoff` asks again on its next pass. With a base, the base must be one of the repository's approved revisions in `WorkspaceSettings`. Then one transaction does the following:

1. Freeze the old binding (`Store.freezeWorkspaceTx`).
2. Write a `machine_fences` row with `fencedBelow = intent.newEpoch` (`recordPendingFenceTx`).
3. Supersede the old workspace's commands under the old epoch (`supersedeCommandsTx`).
4. Allocate the successor's binding through `reserveSiteWorkspaceTx`, on the site of the successor's grant, at the explicit base, with the successor as owner and the new epoch.

If the successor's site is itself a machine, step 4 is replaced: the transaction enqueues the successor's `Provision` through the Milestone 2 sequence, and the binding is reserved only after that `Provisioned` settles at the same commit. The selector is the explicit base as an exact commit. As the contract requires, admission check 5 accepts it, and the host provisions only if the commit is in that machine's object store and reachable from its approvals entry's `base`. Otherwise the machine answers `RefusedByMachine UnknownRepository` and the handoff stays unresolved. `machines relocate` therefore takes a full commit id, never a reference.

The outcome is `SupersededAcrossPartition proof`, where `proof` names the fence row, the base and the new `WorkspaceRef`. A retry with the same operation finds the frozen binding and the fence and converges.

Establishing the successor. The contract requires a new `HandoffStage` and a `HandoffProof`, both owned by this plan. A partition transfer establishes a successor in a new workspace, so every handoff consumer gains an establishing path that never uses `FencedAndSettled`:

- `HandoffStage` (`shikigami-core/src/Shikigami/WorkerSession/Types.hs`) gains `TransferRelocated`. This is an additive stored-value constructor; no `domain/shikigami/worker-session.keiro` command or event changes.
- `retainTransferFence` stores the proof as a `transfer-partition` payload and moves to `TransferRelocated` when `matchesPartition intent proof` holds.
- `WorkerSession.Transfer` gains `HandoffProof = SettledHandoff !FenceProof | RelocatedHandoff !PartitionProof`, and `OwnershipProvider.transfer` takes a `HandoffProof`. `ownershipFingerprint` keeps its bytes for `SettledHandoff` and uses the label `shikigami.worker-session-owner-partition/1` for `RelocatedHandoff`, so existing receipts still match.
- `Objective.Ownership` accepts `SupersededAcrossPartition actual | actual == proof` only for a `RelocatedHandoff`.
- `Handoff` establishes through `establishOwner` generalized to either proof.
- The successor's assignments then resolve the new binding through `Store.sessionWorkspaceTx`. Verify that during implementation and record the result in Surprises & Discoveries.

`WorkerSession.Transfer` is in the provisional `core-exposed-modules` surface and in no export-list surface. The field type change is recorded here and re-pinned. Stored `transfer-fence` payloads keep decoding as `FenceProof`.

Pending fences first. On a new session, the gateway sends `Welcome` with every unapplied fence. Until each is answered with a matching `FenceApplied`, it handles no other frame from that session and sends no command. It then calls `markFenceAppliedTx`. A fence recorded while the machine is connected is sent as a `Fence` frame at once. Plans 120 and 121 make the daemon apply fences to its ledger before handling anything else and refuse later commands under the old epoch with `StaleEpoch`.

Late receipts. A receipt for a `Superseded` command is stored for accounting only. `publishMachineReceipt`, through the extracted `publishToolResult`, finds the attempt superseded or committed and records `recordIndependentToolReceipt` as `AccountingOnly`. The assignment's outcome, cursor and next work do not change, because the current binding and epoch differ (ADR 0060).

Revocation. Covered in Milestone 2 for the relay. Here it is checked against the real daemon: the next session is refused, new commands and retries are refused with `MachineRevoked`, and unresolved commands stay readable.

Linux packaging. The contract makes this milestone the owner of the Nix attributes for the central machine executables on `aarch64-linux` guests; EP-3's contained-backend milestone owns `packages.shikigami-machine`. In `flake.module.nix`, beside `packages.shikigami-runtime` and EP-3's attribute, add `packages.shikigami-machine-gateway`, `packages.shikigami-machine-worker` and `packages.shikigami-machine-admin`. Each builds `machine-distribution:exe:<name>` from the same frozen source and lock. Extend the runtime source filter to include `packs/machine-pack` and `packs/machine-distribution` if EP-3 has not already done so. The gateway's closure brings `warp-tls` and `tls-session-manager` into the Nix build for the first time. Supply them at the versions `cabal.project` pins, the way the build already supplies its other Hackage packages, and record in `docs/dependency-cohort.md` that they now enter the Nix build through these attributes only. Do not add the attributes to `nix/qualification-package.nix`'s seven-package assertion, and leave `nix/qualification/cohort.json` unchanged: neither pack package takes the `shikigami-` prefix. Build each attribute with `bash tests/workspace/build-apple.sh packages.aarch64-linux.<attribute>`, or on the configured remote builder when Cabal configuration stalls (FRIC-21). The `--machine-relay` mode copies these outputs, with EP-3's daemon, into its guests.

Native qualification. Add `--machine-relay` to `tests/workspace/run-apple.sh` (its mode list on line 7) and `tests/workspace/run-linux.sh`. The mode runs two disposable Apple containers on a network created with `container network create`. The first hosts PostgreSQL, the gateway and `shikigami-machine-worker`; the second hosts plan 121's contained daemon, enrolled against the gateway. The daemon's systemd unit sets none of the variables that map to a forbidden key (`PG_CONNECTION_STRING`, the `SHIKIGAMI_KAFKA_*` variables, `ANTHROPIC_API_KEY`, `OPENAI_API_KEY` and `TYPESAFE_API_KEY`), and the second container holds no database credential. A fixture driver, `tests/workspace/prototype/MachineRelay.hs` (new), runs the cases:

- `relay-edit`: an edit and a validation command complete.
- `relay-sever`: the daemon's network is cut with `container network disconnect` while a command runs. After the wait the execution is uncertain and the command `Delivered`. After reconnection there is exactly one settlement.
- `partition-transfer`: a transfer is issued while the network is cut. It returns `FenceUnresolved` until `machines relocate` supplies a base, then `SupersededAcrossPartition`. The old binding is frozen, the successor's binding is at the base, there is one pending fence, and the old epoch's queued commands are `Superseded`.
- `pending-fence-first`: after reconnection the gateway's diagnostics show `FenceApplied` before any other frame of that session.
- `stale-command-refused`: a command under the old epoch is refused with `StaleEpoch`.
- `late-receipt-accounting`: the old daemon's late receipt adds one independent receipt and leaves the assignment's outcome unchanged.
- `revoked`: covered as described above.

Evidence is copied out as `machine-relay-evidence.json`, like the other modes. A zero-case pass is not evidence.

The initiative ADRs. In this milestone write EP-4's ADR, `docs/adr/0137-…` (allocate the next free number then). It records that absence is a queued state, that a timeout is never a failure, that delivery is at-least-once and execution at-most-once per command id, that a partition transfer moves to a new workspace on an explicit operator-approved base with `SupersededAcrossPartition`, and that a pending fence precedes every other exchange. As the contract requires, also add the central half of the unqualified-platform refusal to EP-2's ADR. That half is site selection refusing `workspace.exec` before any reservation for a machine whose profile is `NoProcessProfile`, and installing no process adapter for it. EP-2's ADR already records the machine's half (admission check 8, `UnqualifiedContainment`).


## Concrete Steps

Run from the repository root inside the development shell (`nix develop`). This plan selects no new library: `hasql-notifications` 0.2.5.0 is already in the frozen cohort (`nix/qualification/cohort.json`), and Mori registers it under `hasql/hasql`. Check any bound against Hackage before changing it.

Milestone 1:

```bash
cabal test shikigami-core-test --test-options='-p WorkspaceSite' --test-show-details=direct   # write the golden case first; it passes on today's code
cabal build all
cabal test shikigami-core-test --test-options='-p WorkspaceSite' --test-show-details=direct   # still passes after the change
cabal test shikigami-workers-test --test-options='-p ConfiguredHostSite' --test-show-details=direct
cabal test shikigami-agent-test --test-options='-p LocalSite' --test-show-details=direct
cabal test shikigami-core-postgres-test --test-options='-p Transfer -j1' --test-show-details=direct
just api-baseline            # fails, naming pack-sdk, flow-sdk, core-exposed-modules and the two CLI surfaces
just api-baseline-pin pack-sdk && just api-baseline-pin flow-sdk && just api-baseline-pin core-exposed-modules
just api-baseline-pin cli-shikigami-agent-run && just api-baseline-pin cli-shikigami-local
just api-baseline            # exit 0
```

Milestone 2:

```bash
just new-migration machine-commands
just migration-schema-isolation
cabal test shikigami-workers-test --test-options='-p "Supervisor|FileProvider|GitProvider"' --test-show-details=direct   # unchanged counts after the publication extraction
cabal test machine-pack-test --test-options='-p MachineRelay -j1' --test-show-details=direct
```

Expected shape after Milestone 2:

```text
MachineRelay
  provisionFirst:       OK
  settlesOnce:          OK
  redeliveryConverges:  OK
  lostCommandFrame:     OK
  lostAck:              OK
  forgedPartition:      OK
  absence:              OK
  centralRestart:       OK
  revoked:              OK
  notEnrolled:          OK
  processOnNoProfile:   OK
  wakeBounds:           OK
All 12 tests passed
```

Milestone 3 is the two-Mac procedure above. Milestone 4:

```bash
bash tests/workspace/build-apple.sh packages.aarch64-linux.shikigami-machine-gateway
bash tests/workspace/build-apple.sh packages.aarch64-linux.shikigami-machine-worker
bash tests/workspace/build-apple.sh packages.aarch64-linux.shikigami-machine-admin
cabal test shikigami-core-postgres-test --test-options='-p "Handoff|Transfer|Ownership" -j1' --test-show-details=direct
cabal test machine-pack-test --test-options='-p "MachineRelay|MachinePartition" -j1' --test-show-details=direct
bash tests/workspace/run-apple.sh --machine-relay
```

After every milestone, run the shared checks:

```bash
just haskell-conventions
just domain-value-types
just kernel-fitness
just api-baseline
just keiro-gate api-baseline-v1
cabal test shikigami-core-test shikigami-workers-test shikigami-agent-test
cabal test shikigami-core-postgres-test --test-options='-j1'
```

PostgreSQL suites have exhausted fixture connections under default parallelism (`docs/friction-log/2-default-postgresql-test-parallelism-exhausts-fixture-connections.md`); keep `-j1`. A run that selects zero tests is not evidence.


## Validation and Acceptance

Milestone 1 is accepted when all of the following hold:

- The golden test proves that a central binding and admission encode to the captured bytes and that the binding digest is unchanged.
- A `WorkspaceSettings` grant with `"site": {"provider": "machines", "target": "mac-b"}` decodes, and one without `site` decodes as central.
- The worker suite shows refusals before any reservation for an unregistered provider and for a pack refusal. The worker also refuses to start with an evidence policy on a machine-site repository.
- The agent suite shows the local-operator refusals: a central stored grant or an approvals-file entry does not cover a pack site; declared tools and coding agents are refused off the central site; the site line appears in the confirmation; and every central digest is unchanged.
- Every `FenceOutcome` consumer matches the new constructor explicitly.
- `just api-baseline`, `just kernel-fitness` and `just keiro-gate api-baseline-v1` pass after the named re-pins.

Milestone 2 is accepted when the twelve `MachineRelay` cases pass and these additional checks hold:

- The worker suites for supervisor, file and Git publication pass with unchanged case counts after `publishToolResult` is extracted.
- No command for a workspace is enqueued before its `Provisioned` receipt settles, and the admission's bundle and base equal that receipt's.
- An envelope never contains file content beyond the model's `Replacement`, and the `routing` column is never sent.
- `deliverableCommandsTx` never returns more than the page size.
- A receipt above `MachinePack.Bounds` is refused before parsing and the command stays `Delivered`.
- Each `machines.relay.*` setting outside its range refuses at startup, and so does a fallback below the contract's bound.
- After an expired wait the execution's pending-receipt count is one and no state is failed.
- The log events carry only machine names and command ids.

Milestone 3 is accepted when the five pieces of evidence in its section are observed on two real Macs and recorded in Artifacts. Milestone 4 is accepted when the three Nix attributes build for `aarch64-linux`, every named native case passes with a nonzero count, the Handoff, Transfer and Ownership suites pass with the new establishing path, a transfer without a supplied base against a disconnected machine returns `FenceUnresolved` and changes nothing (asserted first), and both ADR changes are written. Out of scope here, recorded as proposals: a coordinator that chooses an explicit base itself, `grep` on a machine site, and transport of commits between machines.


## Idempotence and Recovery

Every store write is a conditional transition, so repeating a step after a crash converges. `enqueueCommandTx` returns the original command for an equal request and refuses a different one; it never overwrites. Delivery can repeat, because the daemon's ledger makes execution at-most-once per command id. Settlement is one transaction that is safe to repeat: an identical receipt returns `AlreadySettled` and is acknowledged again. `publishMachineReceipt` is safe to repeat, because `recordIndependentToolReceipt` converges on identical repeats and refuses conflicting ones (ADR 0060), and `markPublishedTx` is conditional.

The migration is additive and touches no existing table, so rerunning `just create-database` is safe. Never mutate a retained binding's `site` or `source`; a transfer allocates a new binding. If a partition transfer crashes after the freeze and before the successor allocation commits, the whole transaction rolls back, because the four writes share one transaction. A retry with the same operation repeats it.

A machine that never reconnects leaves its fence pending and its commands `Superseded` or `Unresolved` indefinitely. That is a valid, inspectable state, and EP-5 surfaces it. In Milestone 3 nothing on `mac-a` changes the repository. On `mac-b` the run branch is a proposal: remove it with `git branch -D` and the worktree with `git worktree remove`, both under the daemon's state directory.


## Artifacts and Notes

(Record the Milestone 3 evidence and the Milestone 4 native case list here when they pass.)

Milestone 3 rehearsal, one Mac, 2026-12-01. This is not the gate's evidence. The scripted session made, in order: a create of `NOTES.md`; a replace with a stale digest, answered "the file changed since it was read; read it again"; a diff showing the new file; a status; a commit; a second commit, answered "nothing changed; there is nothing to commit"; and a read of `../../../etc/hosts`, refused centrally before any command. The run's final lines:

```text
local-operator: repository mori://rehearsal/notes at site machines:rehearsal-b
local-operator: commit cb7c59f at site machines:rehearsal-b
local-operator: record 7 approved, 0 refused — shikigami-local ledger --run 7198d88e-de5b-55e0-b3c0-0159d2f29470
```

1. On the machine's checkout, the run branch `shikigami/machine-editor/<key>` holds the commit with the subject `docs: real-use gate`. Its `NOTES.md` is `real-use gate 2026`, and its trailers are `Shikigami-Operation`, `Shikigami-Agent` and `Shikigami-Machine`. `machine.provisioned` names `2fd0cd2`, the machine's `HEAD`.
2. `git -C central cat-file -e <commit>` exits 1.
3. The run's seven rows (one provision, two edit, four Git) are all `settled`. The provision settled 128 ms after it was enqueued, before the first edit was enqueued.
4. The ledger has one `authority.decided` entry per relayed tool call, each followed by `machine.command.settled` naming its command and outcome, plus `machine.provisioned` and `commit.created`. No entry names file content.
5. The daemon logged seven `machine.command.admitted` and seven `machine.host.receipt_retained`. After a restart it logged `machine.host.recovered` and `machine.host.resent`, both with count 0.

Without a site grant, the same run with `--site machines:rehearsal-c` refused before any model call: "no stored grant for this declaration on mori://rehearsal/notes at site machines:rehearsal-c; confirm it once in a terminal with: shikigami-local grant <DECLARATION> --in mori://rehearsal/notes --site machines:rehearsal-c".

`workspace.exec` rehearsal on a Linux machine, 2026-12-03. This is not the gate's evidence either. The Mac ran the gateway, PostgreSQL and `shikigami-machine-agent-run` under the local-operator tier. The machine was a disposable Apple container running the Nix-built `shikigami-machine` (commit `7117b747`) as root under systemd, with `processProfile` set, a Nix-built process image (`legacyPackages.shikigamiProcessImage`) and an approvals file naming three rules: `check` (`sh -c 'cat NOTES.md && wc -c NOTES.md'`), `contain` (probes of identity, mounts and network) and `slow` (`sleep 30`). The script also asked for `unapproved`, which no rule names. A scripted OpenAI-compatible endpoint stood in for the model. The first session's tool results, in order:

```text
replace    {"contentDigest":"sha256:5691eaa2…","path":"NOTES.md"}
check      outcome 0, stdout "linux exec rehearsal\n21 NOTES.md\n"
contain    outcome 0: uid=61004, pwd=/workspace, etc-read-only, scratch-writable,
           host-invisible, no-network, processes=4, HOME=/scratch, PATH=/bin
slow       outcome "deadline expired" after its 3-second timeout, stdout "started\n"
check      timeoutSeconds 4000: "the machine refused: ceiling-exceeded"
unapproved "the machine refused: outside-policy"
status     {"changed":["NOTES.md"],"head":"ba3b354…"}
```

That session then reached the base policy's eight model turns (`defaultModelTurns`), which a declaration can lower but not raise. A second session made the replace, `check`, status and commit:

```text
local-operator: repository mori://rehearsal/notes at site machines:rehearsal-linux
local-operator: commit 140d9c1 at site machines:rehearsal-linux
local-operator: record 5 approved, 0 refused
```

The commit `140d9c1e…` ("docs: linux exec rehearsal", parent `ba3b354`, paths `NOTES.md`) exists in the machine workspace's object store. It is absent from the machine's source repository and the central checkouts. Every settled and refused command row is published. The two `unresolved` rows are a launch and a status from before the fixes in Surprises & Discoveries; they stay inspectable and unpublished.

## Interfaces and Dependencies

Start gates, from the MasterPlan's Exec-Plan Registry: EP-1 Complete for Milestones 1 and 2; plan 121's local-host backend milestone for Milestone 3; plan 121 Complete for Milestone 4. EP-2 is a soft dependency: its admission produces the real refusals and redelivery convergence that Milestone 2's fake imitates.

Contract rules this plan implements as written: `CommandOrigin` with a unique `origin_key`; `SiteHost`'s transfer route; `machines relocate` for the explicit base; the `HandoffStage` and `HandoffProof` additions; the gateway's refusal of a machine-sent `SupersededAcrossPartition`; and the machine-resolved base, with `Provision !BaseSelector` and `Provisioned` carrying the commit and the instruction bundle. EP-1 owns the wire types, their SDK re-exports, the `Role` constructors and the distribution package. This plan adds only its two executables to that package.

Owned by this plan:

- In the kernel: `Shikigami.Workspace.Site` (new); EP-4's pack-SDK additions, which are the `Shikigami.Workspace.Site` module, the facade names `WorkspaceHost`, `DurableAdapter`, `DurableToolContract`, `CapabilityRuntime`, `DispatchContext`, `ExecutionSnapshot` and `ExecutionError`, and the modules `Shikigami.Workspace.Store`, `Shikigami.Workspace.ProcessStore` and `Shikigami.Workspace.GitStore`; the `site` fields of `WorkspaceGrant`, `WorkspaceBinding` and `WorkspaceAdmission`, `reserveSiteWorkspaceTx`, `FlowPack.workspaceSites`, the site parameters of `configuredWorkspaceHostFor` and `lightComposition`, the `--site` options, the site in `LocalGrant` and `grantDigestAt`, the evidence startup refusal, `PartitionProof`, `SupersededAcrossPartition`, `matchesPartition`, `HandoffProof` and `TransferRelocated`.
- In the workers package: `Shikigami.Workspace.Publication.publishToolResult`, extracted from the three publication functions.
- In the pack (`packs/machine-pack`): `MachinePack.Site` and the command functions of `MachinePack.Store` (main library); `MachinePack.Relay` and the gateway's delivery, redelivery, receipt and recover loops (`gateway` sublibrary); `machines relocate`; `RelaySpec`.
- In `packs/machine-distribution`: `shikigami-machine-agent-run` (Milestone 3) and `shikigami-machine-worker` (Milestone 4).
- Elsewhere: the command migration (`machine_commands`, `machine_fences` and `machine_relocations`), the three Milestone 4 Nix attributes, and the `--machine-relay` fixture mode.

Consumed unchanged: `DurableAdapter`, `DurableToolContract` and `installDurableAdapters` (`Shikigami.Capability.Provider`); `DispatchContext` (`Shikigami.Execution.Runner`); the Execution-store functions `publishToolResult` calls; the workspace, process, Git and transfer stores; `TransferIntent`, `FenceProof` and `WorkspaceProvider`. EP-5 reads `inspectCommandTx`, `pendingFencesTx` and the command and fence tables.

Signatures that must exist at the end of Milestone 2, in `Shikigami.Workspace.Site`:

```haskell
selectSite :: [WorkspaceSiteRegistration] -> SiteContext -> WorkspaceSite -> IO (Either SiteRefusal (Maybe SiteHost))
```

and in `MachinePack.Store`:

```haskell
enqueueCommandTx :: CommandEnvelope -> Maybe CommandRouting -> Transaction (Either CommandStoreError EnqueueOutcome)
```

and in `MachinePack.Site`:

```haskell
machinesSite :: WorkspaceSiteRegistration
```


## Revision Notes

2026-12-01: Rewritten against MasterPlan 21's reconciled Integration Points, ADR 0135 and ADR 0136. `Placement` and the retyped `RepositorySource` are replaced by the kernel site port. Machine code moves to the pack. ADR 0027 is replaced by additive changes under ADR 0011 and ADR 0133 with a golden digest test. Enqueue converges on a request digest. Unsettled commands are redelivered on every session. Wakes use `LISTEN` with stated fallbacks. A partition transfer returns `SupersededAcrossPartition`. The real-use gate becomes Milestone 3 and the contained-daemon work moves to Milestone 4. The local-operator root, the evidence refusal and every `FenceOutcome` consumer are now covered, and the control-command origin is named (the contract has since adopted it).

2026-12-01 (later): Aligned with the revised contract. The package is `packs/machine-pack`, with the relay in its `gateway` sublibrary, and the executables are in `packs/machine-distribution`. `CommandOrigin`, `origin_key`, the transfer route, `machines relocate` and the handoff additions are now contract requirements. Settlement reuses an extracted worker publication function. The machine resolves the base: provisioning happens first, and the binding and admission are built from `Provisioned`. EP-1's SDK additions are separated from EP-4's. EP-2's ADR gains the central refusal.

2026-12-01 (review fixes): The real-use gate is now runnable as written with plan 119's commands and settings (`machines offer`, `approve --fingerprint --operator`, `enroll --offer` with the code on standard input, the `SHIKIGAMI_MACHINES_GATEWAY` and `SHIKIGAMI_MACHINES_DAEMON` JSON, and the `openssl` fingerprint). It also uses plan 120's Dhall names and default ceilings, says how `mac-b` builds the daemon and where its approvals file lives, and unsets every variable that maps to a forbidden key. A partition successor on a machine site provisions at the explicit base as an exact commit, which the host checks for reachability. The command states take the `Command` prefix. EP-1's nine SDK re-exports and EP-4's own additions are listed. `machine_relocations` joins Milestone 2's migration, and the `machines.relay.*` settings include the two fallback intervals. Milestone 4 owns three `aarch64-linux` Nix attributes.
