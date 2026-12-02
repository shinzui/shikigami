---
id: 120
slug: enforce-local-machine-policy-over-typed-bound-commands-with-a-retained-ledger
title: "Enforce local machine policy over typed bound commands with a retained ledger"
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
      note: "Allowed principals are never enforced; admitCommand, PolicyRevision and onFence disagree with plan 119 and the MasterPlan; policy format overlaps the local-operator approvals file."
  revisions:
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-01T23:56:36Z
      mode: "update"
      note: "Reconcile with ADR 0136 approvals-file policy, single admission signature and principal enforcement"
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-02T02:58:50Z
      mode: "implement"
      note: "EP-2 Milestone 1: machine section in the approvals file; Milestones 2-4 in progress"
---

# Enforce local machine policy over typed bound commands with a retained ledger

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see
agents/skills/exec-plan/FRICTION.md).


## Purpose / Big Picture

A *machine* is a computer someone owns, such as a second Mac or a Linux build box, that has been enrolled with a central Shikigami deployment. The *daemon* is the one process on that machine, `shikigami-machine`. It connects outbound to the central gateway, receives *commands* (requests to perform one workspace operation, such as "replace this file in this workspace"), and answers each with a *receipt* (the typed outcome). Plan 119 (EP-1) gives the daemon an identity and a session but makes it refuse every command. Plan 121 (EP-3) gives it the physical operations. This plan (EP-2) sits between them and answers the question IR-20 treats as central: when a command arrives, who decides whether this machine will run it?

After this plan the answer is the machine's operator, through the same file a local operator already writes to approve agents on their own Mac. That file is the *approvals file*, `schema/LocalOperator.dhall`, documented in `docs/user/local-operator.md`. It lists the repositories the operator approves and, for each agent and repository, the capabilities (`workspace.read`, `workspace.edit`, `workspace.exec`, `workspace.git`), the approved command rules and a budget. This plan adds one optional section, `machine`, that records what only a machine needs: the process *containment* it has qualified and its resource *ceilings*. A daemon refuses to start on a file without that section. `shikigami-machine reload` re-reads the file without a restart.

Every incoming command passes through one pure, total function, `admitCommand`. It checks the command's *binding* (the machine, workspace, owner epoch, repository, base commit, agent principal and origin the command is tied to) in a fixed order of ten checks. It checks against the file, against the fences this machine has applied, and against the commits this machine provisioned. It returns a typed refusal, or a sealed `AdmittedCommand`, which is the only value EP-3's executor accepts. Nothing in a command can widen the file: the effective permission is the *intersection* of what the central runtime asked for and what the machine's file allows. An agent that has no entry in the file for that repository is refused with `PrincipalNotApproved`, even if the central runtime granted it. A machine whose file says `NoProcessTools` refuses every process operation with `UnqualifiedContainment`, whatever the central side believes.

The daemon also keeps a *ledger* under its state directory. For each workspace it records the highest *fence* the machine has applied and the commit it provisioned. A fence says "refuse every command whose owner epoch is below N in this workspace", and is how a former owner is locked out after an ownership transfer. For each command the ledger records the admitted envelope, the receipt and whether the central side acknowledged it. The ledger survives a restart, refuses to start on a corrupt record, and makes a command delivered twice converge on its first answer.

How to see it working, without a network or a second machine. Inside the development shell:

- `cabal test shikigami-core-test --test-options='-p "approvals file"'` shows the approvals file decoding the new `machine` section and refusing out-of-range ceilings.
- `cabal test machine-pack-test` admits an edit by an approved agent in a provisioned workspace. It refuses the same edit by an unapproved agent with `PrincipalNotApproved`, an edit in a workspace this machine never provisioned with `UnknownRepository`, a process launch on a `NoProcessTools` machine with `UnqualifiedContainment`, and a write below an applied fence with `StaleEpoch`. QuickCheck properties prove admission total and its refusal order fixed.
- A handler case feeds command frames through EP-1's session callback record and shows a redelivered command answered from the ledger instead of being admitted twice.
- Starting the real daemon with an approvals file that has no `machine` section exits non-zero with a message saying so.

This plan is EP-2 of [MasterPlan 21](../masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md). Its Integration Points section is the contract; where this plan and that section disagree, the contract wins. EP-2 needs EP-1 Complete and is a prerequisite of EP-3.


## Progress

- [x] Milestone 1 (2026-12-01): the approvals file has an optional `machine` section. `schema/LocalOperator.dhall` and `Shikigami.Trust.LocalOperator.Approvals` decode and validate it, and `Approvals.default` sets it to `None`. Every existing corpus file still loads, a new corpus file with a `machine` section loads, the `local-operator-file` surface is re-pinned, and the kernel's approvals cases pass.
- [x] Milestone 2 (2026-12-01): in `machine-pack:daemon`, `MachinePack.Policy` builds a `MachinePolicy` from the approvals file and refuses a file with no `machine` section. `MachinePack.Admission` implements `admitCommand` with the contract's ten checks in order, including the provisioned-commit checks and the retried-fence exception. The enumerated cases and QuickCheck properties (totality, refusal precedence, narrowing monotonicity, soundness) pass in `machine-pack-test`.
- [x] Milestone 3 (2026-12-01): `MachinePack.Ledger` retains fences, provisioned commits, admitted envelopes, receipts and acknowledgements with fsync and atomic rename, within the 2 MiB record bound. Recovery after a kill, refusal of a corrupt record, fence raising, provisioned-commit recording and acknowledgement pruning pass.
- [x] Milestone 4 (2026-12-01): `MachinePack.Handler` replaces EP-1's refuse-all handler in the daemon. Duplicate and redelivered commands converge through the ledger, fences are recorded before the next frame, and admitted commands are queued for EP-3's executor without executing. `shikigami-machine reload` changes the policy revision of a running daemon. The daemon refuses an approvals file with no `machine` section. The initiative ADR exists, and every check in Concrete Steps passes.


## Surprises & Discoveries

- 2026-12-01, checked against the working tree at `b3cb6342`: the first reconciled contract placed the machine package and executables where `just kernel-fitness` refuses them. `shikigami-core/test/Shikigami/KernelBoundarySpec.hs` forbids three things: a `shikigami-` prefix under `packs/`, an executable in a pack, and a pack *main* library depending on any Shikigami component except `shikigami-core:flow-sdk` and `shikigami-core:pack-sdk`. The rule checks only the main library and a `bodies` sublibrary, so other named sublibraries may depend on `shikigami-core` directly. The contract was revised: the pack is `packs/machine-pack`, and this plan's modules live in its `daemon` sublibrary, which depends on `shikigami-core` and `shikigami-core:local-host`. The executables are in `packs/machine-distribution`. EP-2 therefore needs no pack-SDK additions.
- 2026-12-01: no test suite in the repository depends on a property-testing library. `QuickCheck` 2.16.0.0 is already in the frozen cohort (`nix/qualification/cohort.json`) as a transitive dependency, and `tasty-quickcheck` is not. `machine-pack-test` therefore depends on `QuickCheck` directly and runs each property inside a `tasty-hunit` case, which adds no package to the solve.
- 2026-12-01: `WorkspaceRef` (`shikigami-core/src/Shikigami/Workspace/Reference.hs`) derives `Eq` but not `Ord`, while the contract's `AdmissionState.provisioned` is a `Map WorkspaceRef …`. Both of its fields are `WorkspaceCoordinate` values, which derive `Ord`. This plan adds `Ord` to `WorkspaceRef`'s deriving clause. That is additive: no exported name changes, so no baseline surface moves.


- 2026-12-01: `cabal test --test-options` splits its argument on spaces, so a tasty pattern such as `/machine policy/ || /machine admission/` cannot be passed through it. Run the binary from `cabal list-bin machine-pack-test` inside `packs/machine-pack` instead. A mutation that let a work operation through at the concurrency ceiling was caught by the enumerated case and by the refusal-precedence and soundness properties.
- 2026-12-01: the first handler run refused nearly every command, because the shared fixture envelopes carry the fixture clock (2026-12-01 10:00 UTC) while the handler reads the real clock, so their deadlines had passed. The handler cases stamp each envelope with the current time and a deadline an hour later. The distribution's supersession step also failed at first: a copied state directory made with `createDirectory` has the process umask's mode, which the daemon refuses; the test sets mode 0700.

## Decision Log

- Decision: The intersection rule is one total pure function, `admitCommand`, evaluated on the machine. Its inputs are the machine's policy, the daemon's own identity, the applied fences, the provisioned commits, the in-flight count, the current time and the command envelope. The central runtime's grant is never an input that can bypass a check.
  Rationale: IR-20 names the machine as the enforcement point and requires a forged or widened command to be refused there. A pure function over explicit inputs is total, property-checkable with no runtime, and cannot be influenced by a compromised central process.
  Date: 2026-11-04

- Decision: The sealed `AdmittedCommand` is the only input EP-3's executor accepts. It has a private constructor, no `Generic`, no JSON decoder and a public read view.
  Rationale: [ADR 0081](../adr/0081-validated-results-use-private-seals-and-public-read-views.md) keeps a seal with its validator. If the executor accepted a raw envelope, some code path could run an operation that admission never saw.
  Date: 2026-11-04

- Decision: The ledger is a directory of fsynced, atomically renamed files, not a local database.
  Rationale: No SQLite binding is registered in Mori, and the contained file adapter already uses the fsync-then-rename practice (`atomic_fact` in `shikigami-workers/cbits/workspace-collector.c`). Retention ends at acknowledgement, so the ledger stays bounded and a scan on start is cheap.
  Date: 2026-11-04

- Decision: The machine's policy is its local-operator approvals file with an optional `machine` section ([ADR 0136](../adr/0136-a-machine-local-policy-is-the-local-operator-approvals-file.md)). The JSON `LocalPolicy`, its fixture, its `classes` list, its read and write prefixes and its `workingTree` field are withdrawn. The section is decoded and validated in the kernel module that owns the file, and the pack only interprets the decoded value. The working-tree rule needs no field: EP-3 provisions from the Git object store and has no operation that reads a working tree.
  Rationale: This is the user's decision of 2026-12-01. The schema file is a stable kernel surface, so its decoder belongs with it. Validating the section in the kernel means `shikigami-local approvals` and the daemon refuse the same malformed file in the same words.
  Date: 2026-12-01

- Decision: Admission has exactly the contract's signature and ten-check order: `admitCommand :: MachinePolicy -> AdmissionState -> UTCTime -> CommandEnvelope -> Either MachineRefusal AdmittedCommand`, with `AdmissionState {machine, fences, inFlight, provisioned}`. The first failing check names the refusal. `PrincipalNotApproved` is enforced at check 6. Every base problem is `UnknownRepository` at check 5. `MachineRevoked` never originates here.
  Rationale: This fixes findings 5 and 6 and the Milestone 2 finding of the 2026-11-30 review. EP-4 maps each refusal to a central command state and relies on one documented precedence.
  Date: 2026-12-01

- Decision: Monotonicity is stated about the policy and the machine's state, not about the envelope. Narrowing the file, raising a fence, raising the in-flight count or forgetting a provisioned workspace never turns a refusal into an admission. The envelope's `principal` does change the outcome, by design. The soundness property is that an admitted command always has an approval entry for its principal on its repository whose capabilities allow its class. The earlier claim that no field of the binding can change the outcome is withdrawn.
  Rationale: Once principals are enforced the old claim is false, and it was why finding 6 went unnoticed. Soundness is the property IR-20 acceptance 2 and 3 actually need.
  Date: 2026-12-01

- Decision: The machine resolves the base. `Provision` carries a `BaseSelector`. Admission accepts it when its text equals the approvals entry's `base` text, or when it is an exact commit: a full lowercase hexadecimal object id of 40 or 64 characters, the explicit base of a partition successor. For an exact commit that differs from the entry's `base` text, the admitted command's `explicitBase` read view is `Just` that commit. EP-3's host then provisions only if the commit is in the approved checkout's object store and reachable from the entry's `base`, and otherwise answers `RefusedByMachine UnknownRepository`. EP-3 resolves the selector in the approved checkout's object store and returns the commit in the `Provisioned` receipt, and the ledger records that commit as the workspace's provisioned commit. Every later command must carry `base = Just` that commit and name a provisioned workspace. An `Integrate` must name only provisioned workspaces.
  Rationale: This is the contract as revised on 2026-12-01. The central host has none of a machine-site repository's objects. Comparing selector text, or recognising an exact commit, keeps admission pure while the machine stays the only place a reference is resolved or reachability is checked. A partition successor on a machine site must start from the explicit approved base, which is a commit rather than the entry's reference. Recording the commit pins every later command to it. The `provisioned` map also makes the contract's "every named workspace is on this machine" condition for `IntegrationClass` decidable at admission.
  Date: 2026-12-01

- Decision: Check 4 has one exception. A `FenceOwner` whose transfer operation id equals the `transfer` that set the retained fence is admitted even though its epoch is below the fence, and EP-3's host answers it from the ledger with the retained outcome. The ledger keeps, with each fence, the `transfer` id and the id of the command whose receipt holds that outcome.
  Rationale: A fence retried from a new attempt carries the former owner's epoch and would otherwise be refused `StaleEpoch` forever, leaving the transfer unable to converge.
  Date: 2026-12-01

- Decision: Check 10 follows the contract. `inFlight` counts every admitted command of any class whose receipt is not yet written. It is compared with `concurrentCommands` only for *work operations* (`Provision`, `ReadFile`, `ListFiles`, `ReplaceFile`, `LaunchProcess`, `GitStatus`, `GitDiff`, `GitCommit`, `Integrate`). *control operations* (`ObserveProcess`, `CancelProcess`, `FenceOwner`, `AdmitWrite`, `Cleanup`) are never refused for concurrency. For `LaunchProcess`, `LaunchInput.seconds` must not exceed the smaller of the rule's deadline and `processSeconds`, and `LaunchInput.outputBytes` must not exceed the smaller of the rule's output limit and `outputBytes`. Admission does not check `diskBytes`; EP-3's host checks it at provisioning.
  Rationale: A full machine must never refuse a cancel or a fence. Cancelling and fencing reduce load or end a former owner's writes, and a refused fence would block an ownership transfer. Observing, write admission and cleanup inspect or release work. The requested bounds of a launch are what the host will actually enforce, so comparing them with both the operator's rule and the machine ceiling refuses an over-large request before anything starts. Admission is pure and cannot know a workspace's disk use.
  Date: 2026-12-01

- Decision: Refusals are retained in the ledger as receipts, like outcomes, so a redelivered command is answered with the same refusal and is not admitted a second time. The one exception is a refusal caused by a full ledger, which is not recorded. The ledger answers duplicate commands only. Resending unacknowledged receipts at a new session is EP-3's alone, from `onSessionOpened`.
  Rationale: The contract's convergence rule ("known with receipt: resend the receipt") then gives one answer per command id. Without retention, a command whose refusal acknowledgement was lost could be redelivered after the in-flight count fell, be admitted, and contradict its first answer. One owner of resending avoids double sends.
  Date: 2026-12-01

- Decision: Until EP-3 lands, the daemon records and queues admitted commands but does not execute them. Nothing consumes the queue, so in-flight commands accumulate, and once they reach `concurrentCommands` later work operations are refused with `CeilingExceeded ConcurrentCommands`. Control operations are still admitted.
  Rationale: The contract makes EP-3 own `executeAdmitted`, the bounded pool and settle-before-send. Any receipt EP-2 invented for an unexecuted command (`Unresolved`, or a refusal) would misreport what happened. A command with no receipt is in progress, which is the truth, and EP-4's absence semantics already treat it safely.
  Date: 2026-12-01

- Decision: `shikigami-machine reload` validates the approvals file itself and refuses without touching the running daemon if the file is invalid. Otherwise it signals the running daemon (SIGHUP, to the process id the daemon recorded under its state directory) and waits for the daemon to publish the new revision. The daemon swaps the policy between two admissions and ends its current session through EP-1's `endSession :: MachineClient -> IO ()`, so the next `Hello` reports the new revision.
  Rationale: The contract gives reload to EP-2, and ADR 0136 says the daemon reloads only on an explicit reload or a restart. Validating before signalling means a typo never reaches a running daemon. Reconnecting is the existing way a machine's facts reach the registry (`recordSessionOpenedTx` takes them).
  Date: 2026-12-01


- Decision: A `ListFiles` prefix may be empty, which lists from the workspace root; any other prefix must pass `validWorkspacePath`. An approval entry with no capabilities allows no class at all, so provisioning, ownership and cleanup follow only an entry that grants one of the four capabilities.
  Rationale: `validWorkspacePath` refuses the empty text, but an empty listing prefix is how the root is named. Following-classes with an empty grant would let an entry with no capabilities provision workspaces.
  Date: 2026-12-01

- Decision: The tests build policies from a test-local `Shape` (hosted, entry capabilities and rules, containment, lowered ceilings), render each shape to a real approvals file in a temporary directory and load it through `loadMachinePolicy`, memoized per shape. Properties run as `ioProperty` over generated scenarios. The totality, monotonicity and soundness generators start from an admissible command of any operation and apply "breakers": the lowest is chosen uniformly from none and checks 1 to 10, and each higher one is added with probability 0.3.
  Rationale: The plan requires policies loaded from Dhall files and values built only through public functions. Memoization keeps 2000 cases per property to about a second. Choosing the lowest breaker uniformly gives every refusal well over the 1% coverage `checkCoverage` requires; `UnqualifiedContainment`, the rarest, appears in about 3.6% of cases.
  Date: 2026-12-01

- Decision: The ledger stores `receipt.json` as the receipt's authenticated frame bytes (`encodeFrame Authenticated (Receipt …)`), and `admitted.json` as `{format, admittedAt, frame}` around the command's frame value. Recovery decodes both through `decodeFrame`, checks the command id against the directory, and refuses anything else. Durable writes live in a new `MachinePack.Durable` (`<name>.tmp-<random>`, fsync, rename, directory fsync, mode 0600, close-on-exec), which `MachinePack.Identity` now uses too.
  Rationale: The protocol module already owns a bounded, validated encoding of both envelopes; a second codec would drift from it. One durable-write helper serves both owners of the state directory.
  Date: 2026-12-01

- Decision: `openLedger` takes an exclusive `flock` on `ledger.lock` through a close-on-exec descriptor, and retries contention every 20 ms for one second before answering `LedgerBusy`. A second open in the same process meets GHC's own file lock, which is treated as contention.
  Rationale: Close-on-exec keeps a spawned Git or tool process from holding the lock after its exec, but a child between fork and exec still holds the descriptor for a moment. Concurrent tests showed it: a reopen right after a close was refused in about one case in three, and always succeeded within one 2 ms retry. EP-3's executor spawns processes, so a daemon restarting during a spawn would otherwise refuse to start.
  Date: 2026-12-01

- Decision: A ledger write that fails inside the handler, other than `LedgerFull` at admission, is fatal. `HandlerEnv.fatal` throws `LedgerFailure` to the daemon's main thread, which ends the session, closes the ledger, logs `machine.ledger.error` and exits 13. Exit status 13 also answers a ledger that cannot be opened at start: corrupt, held by another daemon (`LedgerBusy`) or unwritable.
  Rationale: A daemon that keeps admitting after it could not record a decision would answer a redelivery differently from the first delivery, which breaks convergence. Exiting lets a supervisor restart it against the retained records. A full ledger is the one expected condition, and it has a refusal of its own (`CeilingExceeded ConcurrentCommands`) that is sent without being recorded.
  Date: 2026-12-01

- Decision: `run` refuses an approvals file without a `machine` section before it opens the ledger, so the distribution's existing session check now writes a `NoProcessTools` file for its daemons. Its supersession step copies the identity to a second state directory, because a second `run` on the same directory now exits 13 on the held ledger, and the test asserts that too.
  Rationale: Two daemons sharing one state directory would share one ledger, which the lock now forbids. Supersession is about one identity held in two places, which a copied state directory still exercises.
  Date: 2026-12-01

## Outcomes & Retrospective

Completed 2026-12-01 in four commits (`ef9d640f`, `9e6b8fdb`, `674714e7`, `89444912`). An enrolled machine now decides each command against its own approvals file. `admitCommand` is a pure, total function with ten checks in a fixed order (ADR 0139). Four properties hold at 2000 cases each: totality with coverage of every refusal, refusal precedence, narrowing monotonicity and soundness; a fifth checks the control operations. A mutation of the concurrency check was caught by an enumerated case and two properties. The ledger retains fences, provisioned commits, admitted envelopes, receipts and acknowledgements with fsync and atomic rename; it recovers after a kill and refuses a corrupt record rather than treating it as absent. The handler converges duplicates through the ledger, records a fence before the next frame, and queues admissions for the host. `shikigami-machine reload` changes a running daemon's revision. A file without a `machine` section is refused with exit 2.

Later children inherit:

- `HandlerEnv.admitted`, the bounded queue of `AdmittedCommand` values that plan 121's pool consumes, and `recordReceipt`, which it calls before sending;
- `fenceOutcomeCommand`, for answering a retried `FenceOwner` from the ledger;
- the refusal vocabulary and its order, which plan 122 maps onto the kernel workspace port without re-deciding it.

What differed from the plan:

- An empty `ListFiles` prefix lists from the root, and an entry with no capabilities admits no class.
- The ledger reuses the protocol's frame encodings and shares `MachinePack.Durable` with the identity.
- The ledger lock retries for one second, because a forked child briefly holds the descriptor before its exec.
- A ledger write failure is fatal, with exit status 13.
- The distribution's supersession check now uses a copied state directory, because one state directory admits one daemon.

All of these are in the Decision Log.

Friction: FRIC-135 (`just haskell-conventions` fails at HEAD on untouched files) recurred from plan 119 and was promoted to IR-28. FRIC-136 (`keiro-gate` reads unstaged kernel edits as stale generated code) recurred too, and was accepted with FRIC-6's rule: stage before the gate.

Lessons: shared test fixtures that fix a clock do not suit code that reads the real one; the handler cases needed their own timestamps. Running a pattern selection needs the test binary directly, since `cabal test --test-options` splits on spaces.


## Context and Orientation

Shikigami is a Cabal multi-package Haskell service. The *kernel* is `shikigami-core`. It has a private `library internal` holding the modules, and public components that re-export chosen modules: the main library, `flow-sdk` for flow bodies, `pack-sdk` for packs, and `local-host` for host process adapters of the local-operator tier. All are defined in `shikigami-core/shikigami-core.cabal`. A *pack* is a separate Cabal package under `packs/` that a *distribution* (a library-less package that builds executables from a list of packs) composes. `just kernel-fitness` runs `shikigami-core/test/Shikigami/KernelBoundarySpec.hs`, which keeps a pack's main library on the two SDK components and refuses an executable in a pack.

[ADR 0135](../adr/0135-machine-daemons-ship-as-a-pack-behind-a-kernel-workspace-site-port.md) puts everything that knows what a machine is in the pack package `packs/machine-pack` (Cabal package `machine-pack`, module root `MachinePack`). The kernel gains no namespace. The pack has a main library (SDK-only, holding the pack value, admin verbs, settings and stores), a `protocol` part holding `MachinePack.Types`, `MachinePack.Protocol` and `MachinePack.Bounds` (SDK-only), a `gateway` sublibrary, and a `daemon` sublibrary. The `daemon` sublibrary may depend on `shikigami-core` and `shikigami-core:local-host` directly, and every module this plan creates lives there, under `packs/machine-pack/daemon/MachinePack/`. The executables `shikigami-machine` and `shikigami-machine-gateway` live in the distribution `packs/machine-distribution`. The pack's test suite is `machine-pack-test` (`packs/machine-pack/test/`).

EP-1 creates the pack and the following, all of which this plan consumes:

- `MachinePack.Types`: `MachineId`, `MachineSessionId`, `MachineCommandId`, `OperationClass` (`ProvisionClass | ReadClass | EditClass | ProcessClass | GitClass | IntegrationClass | OwnershipClass | CleanupClass`), `CeilingKind` (`ConcurrentCommands | ProcessSeconds | OutputBytes | DiskBytes`), `ContainmentProfile` (`SystemdCgroupV2 !(WorkspaceCoordinate "process-properties") | NoProcessProfile`), `PolicyRevision` (a newtype over `WorkspaceCoordinate "machine-policy"`), and the closed `MachineRefusal`: `OutsidePolicy !OperationClass | WrongMachine | StaleEpoch | UnknownRepository | PrincipalNotApproved | UnqualifiedContainment | CeilingExceeded !CeilingKind | DeadlinePassed | MalformedCommand | MachineRevoked`.
- `MachinePack.Protocol`:
  - `CommandEnvelope {commandId, binding, operation, deadline, issuedAt}`.
  - `CommandBinding {machine, workspace :: WorkspaceRef, bindingDigest, repository :: RepositoryId, base :: Maybe (WorkspaceCoordinate "git-object"), assignment, principal :: AgentName, owner :: AgentIdentity, epoch :: StateRevision "worker-owner", origin :: CommandOrigin}`.
  - `CommandOrigin`, which is closed: `ToolDispatch {operationId, attemptId, claimOwner, generation :: StateRevision "execution-attempt"}`, or `SiteControl {operationId}` for provisioning, fencing, write admission and cleanup issued by the central workspace host.
  - The closed `MachineOperation`: `Provision !BaseSelector`, `ReadFile`, `ListFiles`, `ReplaceFile !Replacement`, `LaunchProcess !RuleName !LaunchInput`, `ObserveProcess`, `CancelProcess`, `GitStatus`, `GitDiff`, `GitCommit`, `Integrate !(NonEmpty WorkspaceRef)`, `FenceOwner !TransferIntent`, `AdmitWrite`, `Cleanup`. `RuleName` is the approvals file's rule name, the kernel's `RuleName`.
  - The total function `operationClass`.
  - `ReceiptEnvelope {commandId, binding, outcome}`, and the closed `MachineOutcome`, whose `Provisioned` constructor carries the resolved commit and which includes `RefusedByMachine !MachineRefusal`.
  - `FenceEnvelope {workspace :: WorkspaceRef, fencedBelow :: StateRevision "worker-owner", transfer :: OperationId}`.
- `MachinePack.Bounds`: the four size constants. This plan uses the 2 MiB ledger-record bound.
- `MachinePack.Identity`: the state directory (mode 0700) and, inside it, the private key, machine id and gateway pin. EP-1 owns these files; this plan's ledger never writes them.
- `MachinePack.Client`, with its callback record `MachineSessionHandler {onSessionOpened :: MachineSessionId -> IO (), onCommand :: CommandEnvelope -> IO (), onFence :: FenceEnvelope -> IO (), onAck :: MachineCommandId -> IO ()}`, and `sendReceipt`, which queues a receipt until a session exists. The callbacks must not block: they record and enqueue, they never execute. `onSessionOpened` runs after the `Welcome` fences are applied. EP-1 installs a handler that answers every command with `RefusedByMachine MalformedCommand`, and this plan replaces it.
- `MachinePack.Daemon`: the daemon's role composition (`machineDaemonRoleInfo`, with the `enroll` and `run` verbs), the daemon settings (state directory, approvals path, gateway endpoint), and `MachineFacts {platform, containment, policy}`, which the daemon reports in `Hello`. The daemon refuses to start when `database.connection_string`, any `kafka.*` key or any `credentials.providers.*` key is set, and `--check-config` reports the same refusal. The development shell exports `PG_CONNECTION_STRING`, and `ANTHROPIC_API_KEY` maps to `credentials.providers.anthropic.api_key`, so daemon runs and tests unset every variable that maps to a forbidden key.

Terms used below:

- A *workspace* is a private copy of a repository that one assignment edits, addressed by `WorkspaceRef {provider, resource}` (`shikigami-core/src/Shikigami/Workspace/Reference.hs`).
- An *owner epoch* is a `StateRevision "worker-owner"` (`shikigami-core/src/Shikigami/StateRevision.hs`) that increases each time ownership of a workspace is transferred.
- A *fence* is the applied fact that a workspace refuses every command whose epoch is below `fencedBelow`. The retained value is the successor's epoch. The daemon learns fences from the `Welcome` frame, from `Fence` frames and from EP-3's `FenceOwner` command, and records each before handling another frame.
- A *provisioned commit* is the commit EP-3 resolved and checked out when it provisioned a workspace on this machine.
- A *principal* is the agent's declared name (`AgentName`, `shikigami-core/src/Shikigami/Agent/Name.hs`), which is the key the approvals file is written in. The binding's `owner` is the principal's resolved identity, which the central side checks.

The approvals file today. `schema/LocalOperator.dhall` defines `Placement`, `Rule`, `Budget`, `Repository` (`identity`, `source`, `base` defaulting to `"HEAD"`, `placement`), `AgentApproval` (`agent`, `repository`, `capabilities`, `rules`, `budget`) and `Approvals` (`repositories`, `agents`). `shikigami-core/src/Shikigami/Trust/LocalOperator/Approvals.hs` decodes it with `Dhall.inputFile auto` into private `*Input` records, then validates in IO:

- it resolves each repository's `source`, or `mori path <identity>` when the source is omitted, to a Git top level through a `CheckoutResolver`;
- it checks capabilities against `workspaceCapabilityIds`;
- it resolves each rule's program on `PATH`.

The result is the sealed `LocalApprovals`, read through `HasField` views (`repositories`, `approvals`). The related values are `LocalRepository` (`identity`, `source`, `base :: Text`, `placement`), `AgentApproval` (`agent`, `repository`, `capabilities :: Set CapabilityId`, `rules :: [ApprovedRule]`, `budget`) and `ApprovedRule` (`name :: RuleName`, `program`, `arguments`, `inherit`, `deadline :: LaunchDeadline`, `outputLimit :: OutputLimit`).

`loadLocalApprovals :: CheckoutResolver -> FilePath -> IO (Either ApprovalsError LocalApprovals)` treats a missing file as empty. `approvalFor` finds an entry. The production resolver is `processCheckoutResolver` in `shikigami-core/local-host/Shikigami/Workspace/Local/Checkout.hs`. The file's kernel tests are the `"approvals file"` group in `shikigami-core/test/Shikigami/LocalOperatorSpec.hs`. Interactive confirmations are a separate store (`StoredGrant` in `shikigami-core/src/Shikigami/Trust/LocalOperator/Grant.hs`), and a machine never reads them (ADR 0136).

The v1 baseline. [ADR 0133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md) names every public surface in `api-baseline/surfaces.dhall`, as described in `docs/architecture/api-baseline.md`. The approvals file is the Stable surface `local-operator-file`. It is a `DhallSchema` check that pins `schema/LocalOperator.dhall`'s semantic hash and requires every file under `api-baseline/corpus/operator/` to keep loading; today those are `campaign-in-place.dhall` and `maintainer-approval.dhall`. An additive change, such as a new field with a default, is reported as *changed*. It needs a reviewed re-pin (`just api-baseline-pin local-operator-file`) and, by ADR 0136, a new corpus file. `just api-baseline` checks every surface, after `cabal build api-baseline shikigami shikigami-agent-run shikigami-core`.

Values that already exist and are reused:

- `shikigami-core/src/Shikigami/Workspace/Value.hs`: `WorkspaceCoordinate (scope :: Symbol)` (built by `workspaceCoordinate`, read by `workspaceCoordinateText`), `ProcessSeconds` (1 to 3600, `parseProcessSeconds :: Int -> Either Text ProcessSeconds`) and `ProcessOutputBytes` (1 to 1048576, `parseProcessOutputBytes`).
- `shikigami-core/src/Shikigami/Workspace/ProcessPolicy.hs`: `IdentityRange`, built by `mkIdentityRange :: IdentityRangeInput -> Either Text IdentityRange`. The first id is at least 1000, and the range spans fewer than 65536 ids.
- `shikigami-core/src/Shikigami/Workspace/Process.hs`: `digestText` (`sha256:` followed by 64 hexadecimal characters).
- `shikigami-core/src/Shikigami/Workspace/Instructions.hs`: `validWorkspacePath`, which refuses empty, absolute, `.`, `..`, `.git` and control-character paths.
- `shikigami-core/src/Shikigami/Decision/Contract.hs`: `versionedDigest :: ToJSON a => Text -> a -> Text`.
- `Shikigami.Capability.Overlay`: `CapabilityId` and `capabilityIdText`.

Decisions that bind this plan:

- [ADR 0136](../adr/0136-a-machine-local-policy-is-the-local-operator-approvals-file.md) makes the approvals file the policy, fixes the capability-to-class mapping, forbids stored confirmations on a machine, and has the daemon reload only on restart or an explicit reload.
- [ADR 0135](../adr/0135-machine-daemons-ship-as-a-pack-behind-a-kernel-workspace-site-port.md) puts machines in a pack.
- [ADR 0123](../adr/0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md) and [ADR 0124](../adr/0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md): the central runtime still obtains fresh exact authorization from the composed authority ([ADR 0036](../adr/0036-external-agent-actions-require-fresh-exact-authorization.md)) before it binds and sends a command. The machine's file is a second, independent gate, never a replacement.
- [ADR 0063](../adr/0063-handoffs-establish-epochs-only-after-fences-and-versioned-owner-receipts.md): an owner epoch is checked at the effect boundary, which on the machine is admission plus the fence view it reads.
- [ADR 0080](../adr/0080-opaque-checked-values-do-not-expose-generic-construction.md) and [ADR 0081](../adr/0081-validated-results-use-private-seals-and-public-read-views.md): checked values have private constructors, and a validated result is sealed behind a public read view.
- [ADR 0085](../adr/0085-attempt-fencing-retains-its-owner-token-and-generation-scope.md): the origin's `ClaimOwner` and generation keep their scopes. Admission carries them and never converts them.
- [ADR 0091](../adr/0091-operation-uncertainty-and-call-ordinals-retain-their-meanings.md): closed sums, not booleans.
- [ADR 0101](../adr/0101-process-intent-decoding-preserves-launch-and-receipt-uncertainty.md): a retained record that cannot be decoded is a refusal, never absence.
- [ADR 0011](../adr/0011-defaulted-agent-fields-preserve-journal-codec-compatibility.md): a new field with a default keeps old inputs loading.

The cross-repository standards are [the domain scalar standard](mori://shinzui/keiro-runtime-patterns/docs/architecture-domain-newtypes-and-typeids), [the vertical-slice guide](mori://shinzui/keiro-runtime-patterns/docs/architecture-vertical-slice-modules), [the test layout](mori://shinzui/keiro-runtime-patterns/docs/architecture-test-layout) and [the record patterns](mori://shinzui/haskell-jitsurei/docs/core-record-patterns): unprefixed strict fields under `DuplicateRecordFields` and `NoFieldSelectors`, `OverloadedRecordDot` reads, explicit deriving strategies.

Name clash to avoid. `Shikigami.Trust.LocalOperator.Approvals` exports the constructor `UnknownRepository` of `ApprovalsError`, and `MachinePack.Types` exports the refusal `UnknownRepository`. Import the approvals module qualified (`as Approvals`) in every pack module.

This plan changes no workflow body under `shikigami-core/src/Shikigami/Agent/` or `shikigami-core/src/Shikigami/Flow/`, so [docs/workflow-versioning.md](../workflow-versioning.md) requires no patch, and `just keiro-gate` is a confirmation.


## Plan of Work

### Milestone 1: The `machine` section of the approvals file

At the end of this milestone an operator can write a `machine` section in the approvals file, the kernel decodes and validates it, and every existing approvals file keeps loading unchanged. Nothing reads the section yet.

Edit `schema/LocalOperator.dhall`:

- Add three definitions before `Approvals`, as shown below.
- Add a `machine` field to `Approvals.Type`, with `machine = None Machine.Type` in `Approvals.default`.
- Add the three names to the final record: `{ Placement, Rule, Budget, Repository, AgentApproval, Approvals, Containment, Ceilings, Machine }`.
- Extend the header comment with one sentence: only a `shikigami-machine` daemon reads the `machine` section, and a daemon refuses a file without it.

```dhall
-- What a machine served by shikigami-machine has qualified and allows
-- (ADR 0136). Only the daemon reads this section.
let Containment =
      < NoProcessTools
      | SystemdProcess :
          { properties : Text, identities : { first : Natural, count : Natural } }
      >

let Ceilings =
      { Type =
          { concurrentCommands : Natural
          , processSeconds : Natural
          , outputBytes : Natural
          , diskBytes : Natural
          }
      , default =
        { concurrentCommands = 2
        , processSeconds = 600
        , outputBytes = 262144
        , diskBytes = 10737418240
        }
      }

let Machine =
      { Type = { containment : Containment, ceilings : Ceilings.Type }
      , default = { ceilings = Ceilings.default }
      }
```

Edit `shikigami-core/src/Shikigami/Trust/LocalOperator/Approvals.hs`. Add these private inputs, all deriving `FromDhall` generically as the existing inputs do:

- `MachineInput {containment :: ContainmentInput, ceilings :: CeilingsInput}`;
- `ContainmentInput = NoProcessTools | SystemdProcess SystemdInput`;
- `SystemdInput {properties :: Text, identities :: IdentitiesInput}`;
- `IdentitiesInput {first :: Natural, count :: Natural}`;
- `CeilingsInput`, with four `Natural` fields.

Add `machine :: !(Maybe MachineInput)` to `LocalApprovalsInput`. Add the validated, exported values:

```haskell
-- | What a machine has qualified for processes.
data MachineContainment
  = NoProcessTools
  | SystemdProcess !(WorkspaceCoordinate "process-properties") !IdentityRange
  deriving stock (Eq, Show)

-- | 1 to 64 commands admitted and not yet settled.
newtype CommandConcurrency = CommandConcurrency Natural deriving stock (Eq, Ord, Show)
mkCommandConcurrency :: Natural -> Either Text CommandConcurrency
commandConcurrencyNumber :: CommandConcurrency -> Natural

-- | 1 MiB to 1 TiB.
newtype DiskAllowance = DiskAllowance Natural deriving stock (Eq, Ord, Show)
mkDiskAllowance :: Natural -> Either Text DiskAllowance
diskAllowanceBytes :: DiskAllowance -> Natural

data MachineCeilings = MachineCeilings
  { concurrentCommands :: !CommandConcurrency,
    processSeconds :: !ProcessSeconds,
    outputBytes :: !ProcessOutputBytes,
    diskBytes :: !DiskAllowance
  }
  deriving stock (Eq, Show)

-- | The validated machine section, read through HasField views
-- (containment, ceilings).
data MachineSection = MachineSection !MachineContainment !MachineCeilings
  deriving stock (Eq, Show)
```

`LocalApprovals` gains a third positional field, `!(Maybe MachineSection)`, with a `HasField "machine" LocalApprovals (Maybe MachineSection)` instance. `emptyApprovals` uses `Nothing`. The constructor is not exported, so no caller outside the module changes. `ApprovalsError` gains `InvalidMachineSection !Text`, rendered as `"the machine section is invalid: " <> detail`.

Validation of the section runs after the repositories and approvals are validated:

- `properties` must satisfy `digestText`, and becomes a `WorkspaceCoordinate "process-properties"`.
- `identities` becomes an `IdentityRange` through `mkIdentityRange`, with `firstId = first` and `lastId = first + count - 1`. A `count` of 0 is refused.
- `concurrentCommands` goes through `mkCommandConcurrency`, `diskBytes` through `mkDiskAllowance`, and `processSeconds` and `outputBytes` through `parseProcessSeconds` and `parseProcessOutputBytes`.
- A `Natural` is converted to `Int` only after checking that it is at most `maxBound :: Int`, so a huge value is refused instead of wrapping.

The new constructors `NoProcessTools` and `SystemdProcess` are kernel names. They do not clash with `MachinePack.Types`, whose profile constructor is `NoProcessProfile`.

In the same commit, add `Ord` to the stock deriving clause of `WorkspaceRef` in `shikigami-core/src/Shikigami/Workspace/Reference.hs` (see Surprises & Discoveries).

Add a corpus file, `api-baseline/corpus/operator/machine-host.dhall` (new). It is an approvals file a machine operator would write: one repository, one agent with `workspace.read`, `workspace.edit` and `workspace.git`, and `machine = Some L.Machine::{ containment = L.Containment.NoProcessTools }`. Keep both existing corpus files unchanged.

Add a short subsection, "Serving a machine", to `docs/user/local-operator.md` after "The explicit approvals file". It explains that:

- a `shikigami-machine` daemon reads the same file and requires a `machine` section;
- what each value in the section means;
- a repository entry's `base` is the selector the machine provisions from;
- `shikigami-machine reload` applies an edit;
- stored confirmations do not apply on a machine.

Add kernel cases to the `"approvals file"` group of `shikigami-core/test/Shikigami/LocalOperatorSpec.hs`, using its existing `withCheckout` helper and temporary files:

- a file with no `machine` section loads with `machine == Nothing`;
- a file with `L.Machine::{ containment = L.Containment.NoProcessTools }` loads with the default ceilings;
- a `SystemdProcess` section with a valid digest and range loads;
- each of these is refused with `InvalidMachineSection`: `concurrentCommands = 0` or `65`, `processSeconds = 3601`, `outputBytes = 0`, `diskBytes = 1024`, `count = 0`, `first = 999`, and a `properties` value that is not a digest.

Run `just api-baseline` and see `local-operator-file` reported as changed: the hash moved and every corpus file still loads. Re-pin it, then run `just api-baseline` again to a clean result.

### Milestone 2: The machine policy and admission

At the end of this milestone the daemon sublibrary can turn an approvals file into a `MachinePolicy` and decide any command against it, purely, with property evidence. Nothing is wired into the daemon yet. The modules depend on `shikigami-core` directly; no pack-SDK addition is made.

Create `packs/machine-pack/daemon/MachinePack/Policy.hs` (new), listed in the `library daemon` stanza of `packs/machine-pack/machine-pack.cabal`:

```haskell
-- | A machine's policy: its approvals file with a machine section, sealed.
data MachinePolicy  -- constructor private

-- Read views (HasField): containment :: MachineContainment,
-- ceilings :: MachineCeilings, repositories :: [HostedRepository].

data HostedRepository = HostedRepository
  { identity :: !RepositoryId,
    source :: !FilePath,                  -- the machine's own checkout
    base :: !Text,                        -- the approved selector, a commit or a reference
    placement :: !Approvals.WorkspacePlacement
  }
  deriving stock (Eq, Show)

data PolicyError
  = NoMachineSection
  | ApprovalsInvalid !Approvals.ApprovalsError
  deriving stock (Eq, Show)

machinePolicy :: Approvals.LocalApprovals -> Either PolicyError MachinePolicy
loadMachinePolicy :: Approvals.CheckoutResolver -> FilePath -> IO (Either PolicyError MachinePolicy)
renderPolicyError :: PolicyError -> Text
policyRevision :: MachinePolicy -> PolicyRevision
containmentProfile :: MachinePolicy -> ContainmentProfile
approvalOf :: MachinePolicy -> AgentName -> RepositoryId -> Maybe Approvals.AgentApproval
allowedClasses :: Approvals.AgentApproval -> Set OperationClass
```

`machinePolicy` refuses `NoMachineSection` when `approvals.machine` is `Nothing`. A missing file loads as `emptyApprovals`, so it is refused the same way. Otherwise it indexes the repositories by identity and the approvals by `(agent, repository)`. `loadMachinePolicy` is `loadLocalApprovals` followed by `machinePolicy`, and the daemon passes `processCheckoutResolver`. The policy is built only from the file. Nothing in the daemon reads the stored-confirmation store, so interactive confirmations never grant anything on a machine.

`allowedClasses` is the contract's mapping, exactly:

- `workspace.read` allows `ReadClass`;
- `workspace.edit` allows `EditClass`;
- `workspace.git` allows `GitClass` and `IntegrationClass`;
- `workspace.exec` allows `ProcessClass`, restricted to the entry's named rules at check 9;
- `ProvisionClass`, `OwnershipClass` and `CleanupClass` are allowed when any of the four is.

The contract's condition that every workspace an integration names be on this machine is enforced at check 5 through `provisioned`.

`policyRevision` is `PolicyRevision (workspaceCoordinate (versionedDigest "shikigami.machine-policy/1" canonical))`. `canonical` is a private `ToJSON` record built from the read views:

- repositories, sorted by identity: identity text, source path, base text and placement;
- approvals, sorted by agent and repository: capabilities (sorted), rules sorted by name (name, program path, arguments, inherit, deadline seconds, output bytes), and budget;
- the machine section: containment tag, properties digest, identity range and the four ceiling numbers.

Two files that differ only in list order have the same revision, and a file that changes any decoded value has a different one. `containmentProfile` maps `NoProcessTools` to `NoProcessProfile` and `SystemdProcess properties _` to `SystemdCgroupV2 properties`. The daemon reports both values in `MachineFacts`.

Create `packs/machine-pack/daemon/MachinePack/Admission.hs` (new):

```haskell
-- | Applied fences: per workspace, the greatest fencedBelow applied and the
-- transfer that set it.
newtype FenceView = FenceView (Map WorkspaceRef AppliedFence)
data AppliedFence = AppliedFence {fencedBelow :: !(StateRevision "worker-owner"), transfer :: !OperationId}
emptyFences :: FenceView
raiseFence :: FenceEnvelope -> FenceView -> FenceView     -- keeps the maximum
appliedFence :: WorkspaceRef -> FenceView -> Maybe AppliedFence

data AdmissionState = AdmissionState
  { machine :: !MachineId,
    fences :: !FenceView,
    inFlight :: !Natural,
    provisioned :: !(Map WorkspaceRef (WorkspaceCoordinate "git-object"))
  }

admitCommand ::
  MachinePolicy -> AdmissionState -> UTCTime -> CommandEnvelope ->
  Either MachineRefusal AdmittedCommand

-- Sealed: constructor private, no Generic, no FromJSON.
data AdmittedCommand
-- Read views (HasField): envelope :: CommandEnvelope,
-- operationClass :: OperationClass, repository :: HostedRepository,
-- rule :: Maybe Approvals.ApprovedRule, retriedFence :: Bool,
-- explicitBase :: Maybe (WorkspaceCoordinate "git-object"),
-- admittedAt :: UTCTime.
```

`admitCommand` runs these checks in this order, and the first that fails names the refusal. The module header repeats the list, because EP-4 relies on it.

1. `MalformedCommand` when the envelope is internally inconsistent:
   - `issuedAt` is after `deadline`;
   - a `Provision` carries `base = Just _`, or any other operation carries `base = Nothing`;
   - a `ToolDispatch` origin's `generation` is not above `initialRevision`;
   - a path-bearing operation (`ReadFile`, `ListFiles`, `ReplaceFile`) names a path that `validWorkspacePath` refuses.
2. `DeadlinePassed` when `deadline <= now`.
3. `WrongMachine` when `binding.machine /= state.machine`.
4. `StaleEpoch` when `appliedFence binding.workspace state.fences` is `Just f` and `binding.epoch < f.fencedBelow`. There is one exception: the operation is `FenceOwner intent` and the intent's transfer operation id equals `f.transfer`. That command is admitted with `retriedFence = True`, and EP-3's host answers it from the ledger with the retained outcome. An epoch equal to `f.fencedBelow` is the successor's and is admitted.
5. `UnknownRepository` in three cases:
   - the policy hosts no repository with identity `binding.repository`;
   - the operation is `Provision selector` and the selector is neither the hosted repository's `base` text nor an exact commit (a full lowercase hexadecimal object id of 40 or 64 characters, the explicit base of a partition successor). An exact commit that differs from the entry's `base` text is admitted with `explicitBase = Just commit`. EP-3's host provisions it only if the commit is in the approved checkout's object store and reachable from the entry's `base`, and otherwise answers `RefusedByMachine UnknownRepository`;
   - any other operation where the workspace is not in `provisioned`, or `binding.base` differs from the recorded commit, or the operation is `Integrate refs` and some ref is not in `provisioned`.
6. `PrincipalNotApproved` when `approvalOf policy binding.principal binding.repository` is `Nothing`.
7. `OutsidePolicy cls` when `cls = operationClass operation` is not in `allowedClasses entry`.
8. `UnqualifiedContainment` when `cls == ProcessClass` and the policy's containment is `NoProcessTools`.
9. `OutsidePolicy ProcessClass` when the operation is `LaunchProcess name _` and no rule in `entry.rules` has that `RuleName`.
10. `CeilingExceeded kind`. `inFlight` is compared with `concurrentCommands` for work operations only. For `LaunchProcess`, `LaunchInput.seconds` must not exceed the smaller of the rule's deadline and `processSeconds`, and `LaunchInput.outputBytes` must not exceed the smaller of the rule's output limit and `outputBytes`. The kinds are checked in this order:
    - `ConcurrentCommands` when the operation is one of the *work operations* (`Provision`, `ReadFile`, `ListFiles`, `ReplaceFile`, `LaunchProcess`, `GitStatus`, `GitDiff`, `GitCommit`, `Integrate`) and `inFlight >= concurrentCommands`. The *control operations* (`ObserveProcess`, `CancelProcess`, `FenceOwner`, `AdmitWrite`, `Cleanup`) are never refused for concurrency, though they count toward `inFlight`. This selector has an explicit branch per constructor;
    - `ProcessSeconds` when a `LaunchProcess` input's `seconds` exceeds `min (launchDeadlineSeconds rule.deadline) processSeconds`;
    - `OutputBytes` when its `outputBytes` exceeds `min (outputLimitBytes rule.outputLimit) outputBytes`.

    Admission does not check `diskBytes`; EP-3's host checks it at provisioning.

On success the result seals the envelope, the class, the hosted repository, the named rule (for `LaunchProcess` only), the retried-fence flag, the explicit base (for an exact-commit `Provision` only) and `now`. The function is total. Every `MachineOperation` constructor has an explicit branch in each selector: the base-presence and path checks of step 1, the step-4 exception, the step-5 workspace check, the step-9 rule check and the step-10 ceiling exemption. There is no wildcard over `MachineOperation`, so adding a constructor fails to compile.

Tests go in `machine-pack-test`. Add `machine-pack:daemon` (if not already present) and `QuickCheck` to its `build-depends`. Add the spec modules `MachinePack.PolicySpec` and `MachinePack.AdmissionSpec`, registered in `test/Main.hs` and `other-modules`. Write the approvals inputs as temporary Dhall files, loaded through `loadLocalApprovals` with a test `CheckoutResolver` that points at a temporary Git checkout. The enumerated cases are listed under Validation and Acceptance.

The property generators build policy inputs, `AdmissionState` and `CommandEnvelope` values only through EP-1's checked parsers and this module's public functions. Each property runs through `quickCheckWithResult stdArgs {maxSuccess = 2000}` inside a `testCase` that asserts `isSuccess`:

- **Totality.** For any generated input, forcing the result to normal form (through `show` of the refusal or of the admitted view) terminates without an exception. `checkCoverage` requires every `MachineOperation` constructor, and every `MachineRefusal` constructor except `MachineRevoked`, to appear in at least 1% of cases.
- **Refusal precedence.** Start from a generated admitted process launch in a provisioned workspace, under a `SystemdProcess` policy with `workspace.exec`. Apply a random non-empty subset of ten *breakers*, each of which falsifies exactly one check:
  1. `issuedAt` after the deadline;
  2. now past the deadline;
  3. another machine id;
  4. a fence above the epoch with another transfer id;
  5. the workspace removed from `provisioned` (for a generated `Provision` baseline, a selector that is neither the entry's base text nor an exact commit);
  6. an unapproved principal;
  7. the `workspace.exec` capability removed;
  8. containment switched to `NoProcessTools`;
  9. an unnamed rule;
  10. in-flight at the ceiling, or launch seconds above the smaller of the rule's deadline and `processSeconds` (the baseline is a launch, a work operation).

  The result must be the refusal of the lowest-numbered breaker applied.
- **Monotonicity.** For any input that is refused, the same envelope is still refused after any of these narrowings: removing a repository, an approval entry, a capability or a rule; switching containment to `NoProcessTools`; lowering a ceiling; raising a fence under another transfer id; raising `inFlight`; or removing an entry from `provisioned`.
- **Control operations.** For any input whose only failing check would be the concurrency ceiling, a control operation is admitted whatever `inFlight` is.
- **Soundness.** Whenever `admitCommand` admits, all of the following hold:
  - `binding.machine == state.machine` and `deadline > now`;
  - the repository is hosted;
  - unless `retriedFence` is set, the epoch is not below the fence;
  - for a non-`Provision` operation, the workspace is in `provisioned` at `binding.base`;
  - for a `Provision`, the selector is the entry's `base` text or an exact commit. `explicitBase` is `Just` exactly when it is an exact commit that differs from that text;
  - for a `LaunchProcess`, `seconds <= min (rule deadline) processSeconds` and `outputBytes <= min (rule output limit) outputBytes`;
  - for a work operation, `inFlight < concurrentCommands`;
  - `approvalOf policy binding.principal binding.repository` is `Just entry`, and `operationClass operation` is in `allowedClasses entry`.

  No envelope can widen the file.

Add compiler controls proving that `CommandConcurrency` and `DiskAllowance` (kernel values, controls in `tests/types/opaque-values.py`) and `AdmittedCommand` and `MachinePolicy` (pack values, controls in EP-1's `tests/types/machine-values.py`) cannot be built by `coerce`, record construction or `Generic.to`. `machine-values.py` locates the `machine-pack` main library unit. Extend it to also pass the `machine-pack:daemon` unit, and add `machine-pack:daemon` to the `cabal build` line of the `domain-value-types` recipe in `justfile`.

### Milestone 3: The ledger

At the end of this milestone the daemon has a crash-safe record of fences, provisioned commits and commands, which recovers after a kill and refuses to start on corruption.

Create `packs/machine-pack/daemon/MachinePack/Ledger.hs` (new). It shares the state directory that `MachinePack.Identity` creates and never touches the identity files:

```text
<state>/
  (identity files)           owned by MachinePack.Identity (EP-1)
  ledger.lock                held with an exclusive flock while the daemon runs
  daemon.pid                 the running daemon's process id, for reload
  policy-revision            the revision the daemon last loaded
  workspaces/<key>.json      {format, workspace, fencedBelow?, transfer?, fenceCommand?, provisioned?}
  commands/<commandId>/
    admitted.json            the admitted envelope and admittedAt (absent for a refusal)
    receipt.json             the ReceiptEnvelope, once produced or refused
    ack                      empty marker once the central side acknowledged
```

`<key>` is the hexadecimal part of `versionedDigest "shikigami.machine-workspace-key/1"` over the workspace reference. Every write creates `<name>.tmp-<random>` in the target directory, writes it, fsyncs the file, renames it over the final name, then fsyncs the directory. Use `System.Posix.Unistd.fileSynchronise` from the `unix` boot package. If the shell's `unix` is older than 2.8 and lacks it, use a one-line FFI import of `fsync`. A record whose encoding exceeds the ledger bound in `MachinePack.Bounds` (2 MiB) is never written: the write returns `LedgerRecordTooLarge`.

```haskell
data Ledger  -- handle: root, lock, in-memory FenceView, provisioned map and command index

data LedgerState = LedgerState
  { fences :: !FenceView,
    provisioned :: !(Map WorkspaceRef (WorkspaceCoordinate "git-object")),
    inProgress :: ![CommandEnvelope],     -- admitted, no receipt
    unacknowledged :: ![ReceiptEnvelope]  -- receipt, no ack (EP-3 resends these)
  }

data Known = Unknown | KnownInProgress | KnownWithReceipt !ReceiptEnvelope

data LedgerError
  = LedgerCorrupt !FilePath
  | LedgerBusy
  | LedgerUnavailable !Text
  | LedgerFull
  | LedgerRecordTooLarge

openLedger :: FilePath -> IO (Either LedgerError (Ledger, LedgerState))   -- lock, recover
recoverLedger :: FilePath -> IO (Either LedgerError LedgerState)          -- read only, refuses corruption
lookupCommand :: Ledger -> MachineCommandId -> IO Known
recordAdmitted :: Ledger -> AdmittedCommand -> IO (Either LedgerError ())
recordReceipt :: Ledger -> ReceiptEnvelope -> IO (Either LedgerError ())
recordAck :: Ledger -> MachineCommandId -> IO (Either LedgerError ())
applyFence :: Ledger -> Maybe MachineCommandId -> FenceEnvelope -> IO (Either LedgerError ())
fenceOutcomeCommand :: Ledger -> WorkspaceRef -> IO (Maybe MachineCommandId)
admissionState :: Ledger -> MachineId -> IO AdmissionState
unacknowledgedReceipts :: Ledger -> IO [ReceiptEnvelope]
```

`recordReceipt` handles a `Provisioned` outcome specially. It first records the commit as the workspace's provisioned commit, then writes the receipt, so a later command is never admitted against a workspace whose provisioning receipt is missing. `applyFence` keeps the maximum `fencedBelow` per workspace together with its `transfer` id. The `Maybe MachineCommandId` argument is the `FenceOwner` command whose receipt holds the outcome, or `Nothing` for a fence from `Welcome` or a `Fence` frame. `fenceOutcomeCommand` returns that command id for EP-3's retried-fence answer. A lower or equal fence writes nothing and returns `Right ()`.

`inFlight` in `admissionState` is the number of admitted commands, of any class, without a receipt. `recordAck` writes the `ack` marker and then removes the command directory. A crash between the two leaves an acknowledged command that recovery prunes instead of retaining. An acknowledgement for an unknown or already pruned id returns `Right ()`. Workspace records are retained until EP-3's `Cleanup` receipt for that workspace is acknowledged, and are then removed in the same way.

`recoverLedger` decodes every workspace record and every `admitted.json` and `receipt.json`. It removes leftover `*.tmp-*` files without decoding them. It returns `LedgerCorrupt path` for any of these:

- a file that fails to decode or exceeds the bound;
- a `receipt.json` whose `commandId` differs from its directory;
- a command directory with neither an admitted envelope nor a receipt.

It never deletes a record it cannot read.

Bounds: at most 4096 command directories, beyond which `recordAdmitted` and the recording of a refusal return `LedgerFull`; and at most 65536 workspace records. Both numbers are constants in this module.

### Milestone 4: The handler, reload, and the ADR

At the end of this milestone the real daemon admits, refuses, records, converges and reloads. Execution is the only missing piece, and EP-3 adds it.

Create `packs/machine-pack/daemon/MachinePack/Handler.hs` (new):

```haskell
data HandlerEnv = HandlerEnv
  { policy :: !(IORef MachinePolicy),          -- swapped by reload under the lock
    self :: !MachineId,
    ledger :: !Ledger,
    lock :: !(MVar ()),
    admitted :: !(TBQueue AdmittedCommand),   -- consumed by EP-3's executor pool
    sendReceipt :: !(ReceiptEnvelope -> IO ()),
    logger :: !Logger
  }

machineHandler :: HandlerEnv -> MachineSessionHandler
reloadPolicy :: HandlerEnv -> MachinePolicy -> IO ()
```

`onCommand envelope` takes `lock` for the whole decision, so two frames cannot both see room under the ceiling, and returns promptly. It does bounded ledger I/O and never executes anything:

- `lookupCommand` returns `KnownWithReceipt r`: send `r` again.
- `lookupCommand` returns `KnownInProgress`: ignore the duplicate and log `machine.command.duplicate`.
- `lookupCommand` returns `Unknown`: read the policy and `admissionState`, take the current time, and call `admitCommand`.
  - On `Left refusal`, build `ReceiptEnvelope {commandId, binding, outcome = RefusedByMachine refusal}`, record it with `recordReceipt`, then send it. If the ledger is full, send `RefusedByMachine (CeilingExceeded ConcurrentCommands)` without recording.
  - On `Right cmd`, call `recordAdmitted`, then write `cmd` to the queue. Work operations are refused once `inFlight` reaches `concurrentCommands`, but control operations are not. The queue's capacity is therefore the ledger's command bound (4096), which `LedgerFull` already enforces, so a write never blocks. If the queue is ever full, the handler records and sends `RefusedByMachine (CeilingExceeded ConcurrentCommands)` instead.

`onFence fence` takes the lock, calls `applyFence Nothing fence`, and returns only after the fence is durable. EP-1's client answers `FenceApplied` after the callback returns and handles no other frame first. A fence does not retract a command already admitted. EP-3's executor re-reads the fence view before starting an admitted command, and settles it `RefusedByMachine StaleEpoch` if the command has fallen below the fence.

`onAck` calls `recordAck`. `onSessionOpened` is a no-op in this plan. EP-3 fills it to resend unacknowledged receipts, and is the only owner of resending.

A ledger error in any callback is logged as `machine.ledger.error` with its kind and stops the daemon. A corrupt ledger is never worked around.

Edit `packs/machine-pack/daemon/MachinePack/Daemon.hs` (EP-1's daemon composition). The distribution's `packs/machine-distribution/app/machine/Main.hs` is unchanged. On `run`, the daemon does the following in order:

1. Loads the policy with `loadMachinePolicy processCheckoutResolver <approvals path>`. On `Left` it prints `renderPolicyError` to standard error and exits with status 2. For `NoMachineSection` the message is `shikigami-machine: the approvals file has no machine section; add one (docs/user/local-operator.md, "Serving a machine")`.
2. Opens the ledger, refusing to start on any `LedgerError`, and writes `daemon.pid` and `policy-revision`.
3. Logs `machine.policy.loaded` with the revision.
4. Reports `policyRevision` and `containmentProfile` in `MachineFacts`.
5. Installs `machineHandler` in place of EP-1's refuse-all handler.

Nothing consumes the queue until EP-3 lands.

Add the verb `shikigami-machine reload [--json]` beside `enroll` and `run`:

1. It loads the approvals file itself through `loadMachinePolicy`. On `Left` it prints the refusal and exits 2, without signalling anything.
2. It reads `daemon.pid` and confirms that `ledger.lock` is held, which shows that a daemon is running for this state directory. If not, it exits 3 with `no running daemon for <state>`.
3. It sends SIGHUP to that process.
4. It waits up to 10 seconds for `policy-revision` to equal the new revision. On success it prints `reloaded <revision>` (or `{"revision": ...}`) and exits 0. Otherwise it exits 3.

The running daemon's SIGHUP handler re-runs `loadMachinePolicy`. If the result is `Left`, it keeps the old policy and logs `machine.policy.reload-refused`. Otherwise it swaps the policy through `reloadPolicy`, which takes the handler's lock so no admission sees half a change. It then writes `policy-revision`, logs `machine.policy.reloaded` with the old and new revisions, and calls EP-1's `endSession :: MachineClient -> IO ()`, so the client reconnects and the next `Hello` carries the new `MachineFacts`. Commands admitted before a reload keep their admission.

Log events are `machine.command.admitted` (with `operation.class`), `machine.command.refused` (with `refusal.kind` and `operation.class`), `machine.command.duplicate`, `machine.fence.applied` (with the epoch number), `machine.policy.loaded`, `machine.policy.reloaded` and `machine.policy.reload-refused` (with revisions), `machine.ledger.corrupt` (with the path) and `machine.ledger.error`. They never carry the approvals path, a checkout path, key bytes, command payloads or file contents.

Write the initiative ADR the contract assigns to EP-2: `docs/adr/<next>-a-machine-admits-a-command-only-within-the-intersection-of-its-binding-and-its-approvals-file.md`, numbered after the highest existing ADR (0136 on 2026-12-01). It extends ADR 0136 and records:

- the ten-check order and why it is fixed;
- principal enforcement;
- the binding fields and what each prevents (another machine, a former owner, an unprovisioned workspace, a replayed origin);
- the fence semantics (`fencedBelow` is the successor's epoch) and the retried-fence exception;
- base selection and the provisioned commit;
- the convergence rule, including retained refusals;
- the soundness and monotonicity properties;
- that a platform without a qualified profile refuses process operations at both admission points. This plan gives the machine half (`UnqualifiedContainment` at check 8), and EP-4 adds the central half to the same record.

Link the ADR from the MasterPlan's ADR list.


## Concrete Steps

Run everything from the repository root inside the development shell (`nix develop`). First confirm that EP-1 has landed what this plan consumes and that the pack passes the kernel boundary:

```bash
ls packs/machine-pack/machine-pack.cabal packs/machine-pack/daemon/MachinePack/Client.hs packs/machine-pack/daemon/MachinePack/Identity.hs packs/machine-pack/daemon/MachinePack/Daemon.hs packs/machine-distribution/app/machine/Main.hs
grep -rn "onSessionOpened\|LaunchProcess\|BaseSelector" packs/machine-pack/src packs/machine-pack/daemon
just kernel-fitness
```

Milestone 1:

```bash
cabal build shikigami-core
cabal test shikigami-core-test --test-options='-p "approvals file"' --test-show-details=direct
cabal build api-baseline shikigami shikigami-agent-run shikigami-core
just api-baseline                        # expect: local-operator-file changed; corpus loads
just api-baseline-pin local-operator-file
just api-baseline                        # expect: clean
just haskell-conventions
just domain-value-types
```

Milestones 2 and 3:

```bash
cabal build machine-pack:daemon
cabal test machine-pack-test --test-options='-p Policy' --test-show-details=direct
cabal test machine-pack-test --test-options='-p Admission' --test-show-details=direct
cabal test machine-pack-test --test-options='-p Ledger' --test-show-details=direct
just kernel-fitness
just domain-value-types
```

Each selection must report a nonzero number of cases, and each property must print its QuickCheck count (`+++ OK, passed 2000 tests`). A successful empty selection is not evidence.

Milestone 4:

```bash
cabal test machine-pack-test --test-options='-p Handler' --test-show-details=direct
cabal build machine-distribution:exe:shikigami-machine
env -u PG_CONNECTION_STRING -u ANTHROPIC_API_KEY SHIKIGAMI_MACHINES_DAEMON='<settings whose approvals path names a file with no machine section>' \
  "$(cabal list-bin shikigami-machine)" run
echo $?                                  # expect: 2
```

Expected output of the run:

```text
shikigami-machine: the approvals file has no machine section; add one (docs/user/local-operator.md, "Serving a machine")
```

The handler suite covers reload in process. The distribution's test suite (`machine-distribution-test`) runs `shikigami-machine run`, edits a ceiling in its approvals file, runs `shikigami-machine reload --json`, and sees a new revision and exit 0. A broken file then gives exit 2 and an unchanged revision.

Final candidate:

```bash
cabal test all --test-options=-j2 --test-show-details=direct </dev/null
just haskell-conventions
just domain-value-types
just kernel-fitness
just api-baseline
just keiro-gate
git diff --check
```

Every implementation commit follows Conventional Commits and carries the trailers `MasterPlan: docs/masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md`, `ExecPlan: docs/plans/120-enforce-local-machine-policy-over-typed-bound-commands-with-a-retained-ledger.md` and `Intention: intention_01m6m0b6zxebfv3yatcy7fvbgk`.


## Validation and Acceptance

**Milestone 1** is accepted when all of these hold:

- the kernel's `"approvals file"` group passes the Milestone 1 cases;
- `just api-baseline` reports `local-operator-file` as *changed* before the re-pin, and clean after it, with `api-baseline/corpus/operator/machine-host.dhall` present;
- the two older corpus files load unchanged;
- an approvals file written with `Approvals::{…}` completion and no `machine` section decodes exactly as before. If a bare record literal without `machine` no longer decodes, record that in Surprises & Discoveries; the documented form is completion.

**Milestone 2** is accepted when the four properties pass at 2000 cases each and the enumerated cases below pass. They all use one policy: repository `mori://fixture/repo` with base `HEAD`, agent `upgrade-agent` with `workspace.read`, `workspace.edit` and `workspace.git`, containment `NoProcessTools`, and default ceilings. Every envelope is bound to the fixture machine at epoch 3, with a deadline one hour ahead, and the workspace is provisioned at commit `C` with `binding.base = Just C` unless the case says otherwise.

- `Provision` with `base = Nothing` on an unprovisioned workspace:
  - `BaseSelector "HEAD"` is admitted with `explicitBase = Nothing`;
  - a 40-character lowercase hexadecimal commit `E` is admitted with `explicitBase = Just E`, because it is a partition successor's explicit base;
  - `BaseSelector "main"` and a 39-character hexadecimal string are `UnknownRepository`.

  A separate case in the host's own suite, which belongs to EP-3, covers refusing an unreachable `E`.
- `ReadFile`, `ListFiles`, `ReplaceFile`, `GitStatus`, `GitDiff`, `GitCommit`, `FenceOwner`, `AdmitWrite` and `Cleanup` are admitted, and the read view reports the expected class. `Integrate` naming two provisioned workspaces is admitted. Naming one unprovisioned workspace is `UnknownRepository`.
- An edit in an unprovisioned workspace, or with `binding.base = Just D` for another commit `D`, is `UnknownRepository`. An edit with `base = Nothing` is `MalformedCommand`.
- `LaunchProcess`, `ObserveProcess` and `CancelProcess` are `OutsidePolicy ProcessClass`, because the entry has no `workspace.exec`. With `workspace.exec` added, they are `UnqualifiedContainment`. With containment `SystemdProcess` as well, a launch of a named rule is admitted, and a launch of an unnamed `RuleName` is `OutsidePolicy ProcessClass`.
- The admitted edit with `principal = other-agent` is `PrincipalNotApproved`.
- The admitted edit rebound to another `MachineId` is `WrongMachine`.
- With the fence at `fencedBelow = 4`, set by transfer `T`:
  - the epoch-3 edit is `StaleEpoch`, and the epoch-4 edit is admitted;
  - an epoch-3 `FenceOwner` for transfer `T` is admitted with `retriedFence = True`;
  - an epoch-3 `FenceOwner` for another transfer is `StaleEpoch`.
- With `inFlight = 2`:
  - an edit, a `Provision` and a `GitCommit` are each `CeilingExceeded ConcurrentCommands`;
  - `ObserveProcess`, `CancelProcess` (under `SystemdProcess` with `workspace.exec`), `FenceOwner`, `AdmitWrite` and `Cleanup` are each admitted.
- Under `SystemdProcess` with `processSeconds = 600` and `outputBytes = 262144`:
  - a rule with a 900-second deadline accepts a launch requesting 600 seconds and refuses 601 seconds as `CeilingExceeded ProcessSeconds`;
  - a rule with a 300-second deadline refuses 301 seconds the same way;
  - a rule with a 65536-byte output limit accepts 65536 output bytes and refuses 65537 as `CeilingExceeded OutputBytes`;
  - a rule with a 1048576-byte limit refuses 262145.
- A deadline equal to now is `DeadlinePassed`. `issuedAt` after the deadline is `MalformedCommand` even when the deadline has also passed, which shows that check 1 precedes check 2.
- A `ReplaceFile` at `../x` or `.git/config` is `MalformedCommand`.
- A file with no `machine` section is `NoMachineSection`.
- Reordering repositories and approvals leaves `policyRevision` unchanged, and changing one capability changes it.

`just kernel-fitness` passes, and the compiler controls show that `AdmittedCommand` and `MachinePolicy` cannot be forged.

**Milestone 3** is accepted when the `Ledger` cases pass in a temporary directory:

- An admitted command whose handle is closed without a receipt (a simulated kill) is listed under `inProgress` on reopen, and `unacknowledged` is empty.
- After a receipt is recorded, reopening lists it as unacknowledged. After `recordAck` and a reopen, the command directory is gone.
- A `Provisioned` receipt for commit `C` makes `provisioned` hold `C` for that workspace after a reopen.
- `applyFence` at 5 (transfer `T`, command `K`) and then at 4 leaves 5 with `T`, and `fenceOutcomeCommand` returns `K`.
- Truncating `receipt.json` to half its bytes makes `recoverLedger` return `LedgerCorrupt` naming that file.
- A record of 2 MiB plus one byte is refused at write as `LedgerRecordTooLarge`, and the same file planted by hand is `LedgerCorrupt` on recovery.
- The 4097th admitted command is `LedgerFull`.
- A second `openLedger` on the same directory is `LedgerBusy`.
- A leftover `*.tmp-*` file is removed on recovery.
- The identity files EP-1 wrote are byte-identical after every case.

**Milestone 4** is accepted when the `Handler` cases pass through EP-1's `MachineSessionHandler` record with an in-memory receipt sink and no socket:

- The same envelope sent twice is admitted once, and the queue holds one command. After a test receipt is recorded for it, a third delivery resends that receipt and queues nothing.
- A refused envelope sent twice yields two identical refusal receipts and one ledger record.
- A `FenceEnvelope` delivered before a command at the old epoch makes that command `StaleEpoch`.
- With `concurrentCommands = 2` and nothing consuming the queue, the third distinct edit is `CeilingExceeded ConcurrentCommands`.
- `onSessionOpened` sends nothing.
- `reloadPolicy` with a policy lacking `workspace.edit` makes the next edit `OutsidePolicy EditClass` while an earlier admitted command stays queued.
- Log assertions find each event above with its allowed attributes, and find no checkout path, approvals path, key bytes or replacement content in any line.

The daemon run with no `machine` section exits 2 with the message in Concrete Steps. The distribution's reload case passes. The new ADR exists and is linked from the MasterPlan.

**IR-20 acceptance.** Acceptance 2 (local policy forbids a centrally allowed operation, and a forged wider command is refused the same way) is shown by the `PrincipalNotApproved`, `OutsidePolicy` and `UnknownRepository` cases with the soundness property. EP-2's part of acceptance 3 (command binding and principal approval) is shown by the `WrongMachine`, `StaleEpoch`, `UnknownRepository` and `PrincipalNotApproved` cases and the precedence property. The machine half of acceptance 8 is the `UnqualifiedContainment` case.


## Idempotence and Recovery

Loading the policy only reads the file, and the same file always yields the same revision. `reload` validates before signalling and is safe to repeat. A refused reload leaves the running policy unchanged. Re-pinning `local-operator-file` is idempotent: if the re-pin ran before the corpus file existed, add the file and pin again.

Every ledger write is a temporary file renamed into place, so a crash leaves either the old file or the new one, never a partial one. `recordAdmitted` and `recordReceipt` for a known id do not overwrite an existing receipt. `applyFence` never lowers a fence, and `recordAck` is safe to repeat. A corrupt record stops the daemon and names the file. The operator inspects it and removes or restores it by hand; the daemon never deletes a record it cannot read.

Tests use temporary directories only, and never touch an operator's approvals file or state directory. Every kernel edit is additive: the schema field has a default, `LocalApprovals`' constructor is private, and `WorkspaceRef` only gains an `Ord` instance.


## Interfaces and Dependencies

New or changed in the kernel (`shikigami-core`):

- `schema/LocalOperator.dhall` gains `Containment`, `Ceilings`, `Machine` and `Approvals.machine`.
- `Shikigami.Trust.LocalOperator.Approvals` gains:
  - `MachineSection` (read views `containment` and `ceilings`) and `MachineContainment (..)`;
  - `MachineCeilings (..)`, `CommandConcurrency`, `mkCommandConcurrency`, `commandConcurrencyNumber`, `DiskAllowance`, `mkDiskAllowance` and `diskAllowanceBytes`;
  - the `machine` view on `LocalApprovals`, and `InvalidMachineSection`.
- `Shikigami.Workspace.Reference.WorkspaceRef` derives `Ord`.
- `api-baseline/surfaces.dhall` gets a new `local-operator-file` hash, and `api-baseline/corpus/operator/machine-host.dhall` is new.
- `docs/user/local-operator.md` gains the "Serving a machine" subsection.

No pack-SDK addition is made, and `tools/style/module-ownership.json` is unchanged.

New in `machine-pack:daemon` (`packs/machine-pack/daemon/MachinePack/`):

- `Policy`: `MachinePolicy`, `HostedRepository (..)`, `PolicyError (..)`, `machinePolicy`, `loadMachinePolicy`, `renderPolicyError`, `policyRevision`, `containmentProfile`, `approvalOf` and `allowedClasses`.
- `Admission`: `FenceView`, `AppliedFence (..)`, `emptyFences`, `raiseFence`, `appliedFence`, `AdmissionState (..)`, `admitCommand` and `AdmittedCommand`, with its read views.
- `Ledger`: as sketched in Milestone 3.
- `Handler`: `HandlerEnv (..)`, `machineHandler` and `reloadPolicy`.
- Edits to `Daemon`: run wiring, the `reload` verb and SIGHUP handling.

The `daemon` stanza adds `stm` if it is not already present. `machine-pack-test` adds `QuickCheck`, which is already in the cohort, and the spec modules `MachinePack.PolicySpec`, `.AdmissionSpec`, `.LedgerSpec` and `.HandlerSpec`. `machine-distribution-test` gains the reload case. No package enters the solve.

Consumed from EP-1 ([plan 119](119-enroll-machines-and-hold-outbound-daemon-sessions-with-revocable-identities.md), which must be Complete):

- from `MachinePack.Types`: `MachineId`, `MachineSessionId`, `MachineCommandId`, `OperationClass`, `CeilingKind`, `ContainmentProfile`, `PolicyRevision` and `MachineRefusal`;
- from `MachinePack.Protocol`: `CommandEnvelope`, `CommandBinding`, `CommandOrigin`, `MachineOperation` (with `BaseSelector` and `RuleName` payloads), `operationClass`, `ReceiptEnvelope`, `MachineOutcome` (with `Provisioned` carrying the commit) and `FenceEnvelope`;
- `MachinePack.Bounds` and `MachinePack.Identity`'s state directory;
- `MachineSessionHandler` with `onSessionOpened`, `sendReceipt`, and `endSession :: MachineClient -> IO ()` for reload;
- `LaunchInput`, with its `seconds` and `outputBytes` fields (EP-3 specifies them, and EP-1 declares them);
- the client's guarantee that it answers `FenceApplied` only after `onFence` returns;
- `MachinePack.Daemon` with its settings and `MachineFacts`.

Consumed from the existing tree:

- `loadLocalApprovals`, `CheckoutResolver`, `RuleName`, `ApprovedRule` and `processCheckoutResolver`;
- `WorkspaceCoordinate`, `workspaceCoordinate`, `workspaceCoordinateText`, `ProcessSeconds`, `ProcessOutputBytes`, `IdentityRange`, `mkIdentityRange`, `digestText` and `validWorkspacePath`;
- `versionedDigest`, `StateRevision`, `initialRevision`, `WorkspaceRef`, `RepositoryId`, `AgentName`, `CapabilityId` and `capabilityIdText`.

Supplied to later children:

- **EP-3** consumes:
  - `AdmittedCommand` and its read views, including `retriedFence` and `explicitBase`, whose reachability EP-3 checks before provisioning;
  - the `admitted` queue;
  - `recordReceipt`, which records the provisioned commit;
  - `applyFence` with its command id (for `FenceOwner`) and `fenceOutcomeCommand`;
  - `admissionState`, to re-check the fence before start;
  - the ledger's `inProgress` list, for its restart recovery;
  - `unacknowledgedReceipts`, which it resends from `onSessionOpened`.
- **EP-4** relies on the documented ten-check precedence, on `containmentProfile`, and on the fact that `MachineRevoked` never originates here.
- **EP-5** reads `policyRevision`, `allowedClasses` and the ledger's in-progress and unacknowledged counts for `shikigami-machine status|check-policy`.

None of these may change shape without first recording the change in the MasterPlan's Integration Points.


## Revision Notes

2026-12-01: Rewritten against the reconciled Integration Points and ADRs 0135 and 0136. The JSON `LocalPolicy` is replaced by the approvals file's `machine` section, decoded in the kernel and re-pinned with a corpus file. Admission now has the contract's single signature and ten-check order. `PrincipalNotApproved` is enforced and the unreachable base case is removed. Monotonicity is restated, soundness is added, and QuickCheck properties back both. Fences retain `fencedBelow` through `onFence :: FenceEnvelope`. Redelivered commands converge through the ledger, and refusals are retained. The handler queues admitted commands for EP-3 without executing them, and `check-policy` moves to EP-5.

2026-12-01 (second pass): Aligned with the revised contract:

- Modules move to `machine-pack:daemon`, which needs no pack-SDK additions, and the executables to `packs/machine-distribution`.
- `AdmissionState` gains `provisioned`. Check 5 covers base selection and provisioned commits, because the machine resolves the base.
- `CommandBinding.base` is a `Maybe`, and the dispatch fields are `origin`.
- Check 4 admits a retried `FenceOwner` for the same transfer.
- The identity files belong to EP-1's `MachinePack.Identity`.
- `LaunchProcess` carries a `RuleName`.
- Resending unacknowledged receipts is EP-3's alone.
- This plan owns `shikigami-machine reload`.
- The ADR also records the machine half of process refusal on an unqualified platform.
- `WorkspaceRef` gains `Ord` for the contract's maps.

2026-12-01 (review fixes):

- The daemon's forbidden keys are `database.connection_string`, `kafka.*` and `credentials.providers.*`.
- Check 5 also admits an exact-commit `Provision` selector. It is exposed as `explicitBase` for EP-3's reachability check.
- Check 10 bounds launches against the smaller of the rule and the ceiling, and admission does no disk check. (The concurrency exemption removed here was restored the same day, in the next note.)
- Reload ends the session through `endSession`.

2026-12-01 (control operations):

- The concurrency ceiling applies only to work operations. Control operations are never refused for concurrency.
- `diskBytes` is checked by EP-3's host at provisioning.
- The check 10 text, the cases, the precedence and soundness properties, a new control-operation property and the queue capacity are updated to match.
