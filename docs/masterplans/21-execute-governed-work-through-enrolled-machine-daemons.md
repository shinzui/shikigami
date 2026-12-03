---
id: 21
slug: execute-governed-work-through-enrolled-machine-daemons
title: "Execute governed work through enrolled machine daemons"
kind: master-plan
created_at: 2026-11-04T19:25:33Z
intention: "intention_01m6m0b6zxebfv3yatcy7fvbgk"
provenance:
  created_by:
    model: "claude-fable-5-1"
    harness: "claude-code"
    at: 2026-11-04T19:25:33Z
  revisions:
    - model: "gpt-6.1-sol"
      harness: "codex-cli"
      at: 2026-11-12T14:08:07Z
      mode: "update"
      note: "Audit current source, retained evidence and remaining-work relevance at 8d46662a; retain evidence-backed child statuses."
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-01T01:45:35Z
      mode: "update"
      note: "Refresh at 4ff64c81: add pre-start reconciliation gate, open decisions and review findings after the kernel boundary and v1 baseline landed."
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-02T00:25:00Z
      mode: "update"
      note: "Apply 2026-12-01 decisions (ADR 0135/0136, real-use gate), reconcile contract and children, close pre-start gate on approved re-review"
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-02T02:29:14Z
      mode: "implement"
      note: "EP-1 complete; session-check gate passed; client interface notes for EP-2 and EP-3"
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-03T01:50:49Z
      mode: "implement"
      note: "EP-3 M2 done; qualification repair and FRIC-143 recorded across children"
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-03T13:39:13Z
      mode: "implement"
      note: "EP-4 M4: partition relocation, live fences, Linux packaging, ADR 0141; native relay cases moved to plan 123"
  reviews:
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-01T01:45:35Z
      verdict: "changes-requested"
      note: "Children predate ADR 0129/0131/0133; shared protocol has a duplicate constructor, contradictory frame bound, non-converging enqueue and no redelivery."
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-02T00:17:13Z
      verdict: "changes-requested"
      note: "Plan 119 omits the contract's credentials.providers.* refusal, specifies {}-only LaunchInput/ProcessOutput against its own code, and claims kernel-fitness checks protocol; pre-start gate is pre-checked."
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-02T00:24:42Z
      verdict: "approved"
      note: "All four EP-1 blockers verified fixed in contract and plan 119; remaining nits (EP-3 diskBytes check, daemon Nix attribute needing warp-tls) belong to EP-3."
---

# Execute governed work through enrolled machine daemons

This MasterPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.


## Vision & Scope

Deliver [IR-20](../improvement-requests/execute-governed-work-through-machine-daemons.md). After this initiative a person who owns a machine (a developer laptop, a build box, a device host) runs one small process on it, `shikigami-machine`, and the central Shikigami runtime can run the workspace operations it already knows how to run on that machine instead of on its own host. The daemon connects outbound only, over TLS to a new central role `shikigami-machine-gateway`, authenticates with a key pair that never leaves the machine, and offers a closed set of typed workspace operations: provision a private repository copy at an approved commit, bounded read and list, structured file replacement, a supervised validation command, Git status, diff and commit, exact-artifact integration, fence and write admission for ownership transfer, and terminal cleanup. There is no shell. Enrollment is an explicit act on both sides: the central operator offers a one-time code and later approves the machine's key fingerprint, and the machine's operator runs the enrollment with that code and pins the gateway's certificate. Each identity is individually revocable, and a revoked machine is refused at its next connection and on every retry.

The machine is the enforcement point. Its operator writes a local policy file naming the repositories the machine will host and where their Git object stores live, the agent principals it accepts, the operation classes it allows, the containment profile it has qualified, and the resource ceilings it imposes. The daemon admits a command only when the central grant and the local policy both allow it, and nothing in a command can widen the local policy. Every command is bound to the machine's identity, the workspace, the assignment, the owner epoch, the logical operation and the actual attempt, so a captured command cannot run on another machine, under another owner, or twice. A compromised central runtime holding every central credential can therefore do no more on a machine than that machine's local policy already allowed for the repositories it already hosted.

The durable workflow, model calls, objective state, resource accounting and every PostgreSQL store stay in the central runtime exactly as today. The daemon holds no database credential, no model provider credential and no authority client; it holds its own key, its local policy, a ledger of fences it has applied, and the receipts of commands it has executed until the central runtime acknowledges them. Absence is a normal state: a disconnected machine leaves its commands queued and its executions unresolved, never failed; a command already admitted on the machine settles under its own absolute deadline and local cancellation without the central connection; a lost acknowledgement is unknown until the machine's retained receipt settles it exactly once on reconnection; and a timeout alone never counts as failure. Fencing holds across a partition: a transfer away from an unreachable machine starts the successor on an explicit approved base in a new workspace, the old machine receives the pending fence before anything else when it returns, its stale commands are refused, and its late results settle only the former attempt's accounting. The single-host deployment keeps working unchanged: a grant without a machine placement still uses the socket-activated supervisor from [plan 96](../plans/96-provide-governed-mutable-repository-workspaces-for-durable-agents.md).

Operators see enrolled machines, their connection state, platform and containment profile, policy revision, placed assignments, queued and unresolved commands and pending fences through `shikigami machines list|inspect --json` centrally and `shikigami-machine status --json` on the machine, and through exported metrics. Qualification runs on at least two disposable Apple containers behind a severable network, not on the host alone.

Out of scope, as the request states: native macOS containment (a machine without a qualified profile hosts edits and Git but refuses process tools), mobile or intermittently powered devices beyond the disconnected-state contract, coding-agent workers ([ADR 0126](../adr/0126-coding-agents-are-durable-workers-and-batch-qualification-is-tier-scoped.md)) and declared CLI tools and MCP servers ([ADR 0127](../adr/0127-declared-tools-carry-their-authority-and-reach-each-host-through-one-decision.md)) on a machine site (selection refuses them), a machine marketplace, model calls from the daemon, and interactive terminal attachment. Reading a person's uncommitted working tree is excluded by design: the only supported value of the working-tree grant in this delivery is refusal, and the daemon provisions every workspace from the Git object store at an approved commit. Integrating worker commits that live on different machines is excluded as well: the central host receives commit identities, never objects, so exact-artifact integration runs on a machine only when every worker workspace and the integration workspace share that machine, and artifact transport between machines is future work. [A2A interoperability](../improvement-requests/support-a2a-cross-runtime-agent-interoperability.md) connects independent runtimes and is unrelated; [plan 78](../plans/78-run-external-operations-from-durable-flows-through-idempotent-shiki-jobs.md)'s generic executor is not selected. Since 2026-12-01 the machine concept ships as the pack `packs/machine-pack` behind a kernel workspace-site port ([ADR 0135](../adr/0135-machine-daemons-ship-as-a-pack-behind-a-kernel-workspace-site-port.md)). A Mac, or any machine without a qualified profile, hosts provisioning, edits and Git through the `shikigami-core:local-host` backend; a Linux machine with a qualified systemd profile also hosts process tools through the contained backend. The local policy is the machine's local-operator approvals file ([ADR 0136](../adr/0136-a-machine-local-policy-is-the-local-operator-approvals-file.md)). Wherever the text below or the historical sections name a `Shikigami.Machine` core namespace, a JSON policy file, a server command module or worker-package executables, Integration Points supersedes it.


## Decomposition Strategy

Five children in three phases. Phase A is EP-1, the trust and transport slice: machine identity, enrollment and revocation, the central machine registry, the framed protocol with its closed operation and receipt vocabulary, the gateway role that accepts outbound sessions, and the daemon skeleton that enrolls, connects, authenticates and heartbeats but executes nothing. Phase B runs two independent lines against EP-1's types. The machine line is EP-2, local policy and command admission with the retained ledger, followed by EP-3, which hosts the physical workspace operations on the machine with local deadlines and retained receipts. The central line is EP-4, which places assignments on machines, relays bound commands durably, settles receipts through the existing execution owner, and defines absence and partition semantics. Phase C is EP-5, which makes machines observable to operators and qualifies all nine IR-20 acceptance cases together across severable Apple containers.

Trust and transport are separate from policy because they have different proofs and different failure modes. EP-1 is proven by enrollment, authentication, revocation and reconnection against the registry with the daemon executing nothing; its acceptance is about identities and sessions. EP-2 is proven in-process by feeding bound command frames to a pure admission function over a policy file and a fence ledger, with no network and no runtime; its acceptance is about refusals and convergence. Policy is separate from the physical host because the admission rule is pure Haskell that must be total and property-checkable, while EP-3 touches the C-backed contained file adapter, Git object store, systemd units and the output collector and can only be qualified inside a Linux guest. The central relay is its own child because it is the only one that edits the durable execution owner's integration (`Shikigami.Execution.Store` receipt paths, the protected admission snapshot, the workspace catalog and binding, and the worker composition root), and because its semantics for absence and partition are the request's central contract and deserve a PostgreSQL suite of their own against an in-process fake daemon before the real one exists. Observability and qualification are a separate child because the operator surface and metrics need real sessions and real commands, and because IR-20 closure must not be claimed before every acceptance case has evidence from at least two machines behind a severed network.

The decisive architectural choice is that the daemon is thin. The current `shikigami-workspace-supervisor` (`shikigami-workers/src/Shikigami/Workspace/Daemon.hs`) opens the central database, verifies migrations, builds the composed authority ([ADR 0123](../adr/0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md)) and the directory, and serves four requests (`RpcLaunch`, `RpcObserve`, `RpcFence`, `RpcAdmitWrite`) on a kernel-peer-checked Unix socket; its stores (`Workspace.Store`, `ProcessStore`, `GitStore`, `TransferStore`, `CleanupStore`, `ProcessProfileStore`) are PostgreSQL transactions. Running that process on a remote machine would hand every machine a central database credential, which is precisely what the request forbids. Rewriting those stores for a machine-local database would duplicate the durable bookkeeping and introduce a second owner of reservations and epochs. Instead the physical steps that are already separate modules (`ContainedFile`, `GitObjects`, `GitCapture`, `Systemd`, `Collector`, `Provision`, `Allocation`) are exposed behind one physical interface that both the existing supervisor and the new daemon call; the central runtime keeps every reservation, epoch, receipt row and attempt in PostgreSQL; and the daemon retains only its identity, its policy, the fences it has applied and the receipts not yet acknowledged, in fsynced files under its state directory. Receipts enter the central execution owner through the same independent late-receipt path the supervisor uses today (`publishProcessReceipt` in `shikigami-workers/src/Shikigami/Workspace/Supervisor.hs`, which calls `Execution.recordIndependentToolReceipt`), so [ADR 0060](../adr/0060-safe-recovery-spends-new-attempts-and-retains-independent-receipts.md)'s contract is reused rather than reinvented.

Alternatives considered. One ExecPlan was rejected: identity, policy, physical hosting, central relay and qualification cut across core, workers and server, add two roles and two migrations, and have independent proofs. One child per IR-20 acceptance item was rejected because the items share mechanisms (items 1, 4 and 6 all exercise relay and receipts; items 2, 3 and 8 all exercise local admission). A fat daemon that opens the central database was rejected for the credential reason above. Mutual TLS with X.509 client certificates was rejected in favor of a server-authenticated TLS session with the gateway certificate pinned at enrollment plus an Ed25519 challenge-response for the machine: the private key still never leaves the machine, each session is bound to a fresh server nonce, revocation is a registry check at hello, and no certificate authority or client-certificate plumbing is needed; Mori has `crypton` registered (`kazu-yamamoto/crypton`) and `warp-tls`, `wai-websockets` and `websockets` in `yesodweb/wai`, while no X.509 helper is registered. A raw framed TCP stream was rejected in favor of WebSocket over TLS through Warp because the gateway then shares the health routes, proxy and load-balancer behavior the server already has, and `websockets` is already a dependency of both core and workers. A machine-local SQLite ledger was rejected because no SQLite binding is registered in Mori and the file provider already proves fsynced receipt files with atomic publication. Moving an assignment between machines by copying the old workspace was rejected by the request: a move uses fenced handoff and an explicit base. An eighth Cabal package for a lightweight daemon binary was deferred: the physical modules live in `shikigami-workers`, the Nix cohort asserts seven application packages, and [ADR 0003](../adr/0003-a-seventh-package-keeps-one-off-agent-runs-light.md) makes a package split a recorded decision; the first delivery places `shikigami-machine` in `shikigami-workers`, requires that it start with no database, queue or Kafka configuration, and records the weight cost.

Research against `88926307` verified every module, symbol and ADR the children cite. The facts that shaped the decomposition: `Shikigami.Workspace.Protocol` already frames one JSON request per connection with `format` and `action` fields and refuses unknown keys; `Shikigami.Workspace.RpcClient.callRpc` checks kernel peer credentials and validates every reply against its request; `Shikigami.Workspace.ProcessProvider` is the existing `DurableAdapter` that launches through the socket, polls `RpcObserve`, and on timeout throws so the executor keeps the uncertain-effect reservation; `WorkspaceSettings` holds `repositories`, `grants` and an optional `process` block and refuses unknown fields; `WorkspaceBinding` carries `id :: WorkspaceId` (KindID `shikigami_workspace`), `request`, `workspace :: WorkspaceRef`, `repository`, `base`, `policyRevision`, `storageRoot` and `source`; `WorkspaceAdmission` carries the frozen `filePolicy`; `DispatchContext` carries `attemptId`, `owner :: ClaimOwner` and `generation :: StateRevision "execution-attempt"`; `Execution.Store` exposes `recordIndependentToolReceipt`, `recordLateExecutionReceipt`, `markExpiredExecutionAttemptUncertain` and `publishExecutionWake`; `Shikigami.App.Config.Role` is a closed sum with `roleRequiredKeys` and `roleBinary`; `Shikigami.Telemetry.Metrics.ShikigamiMetrics` names instruments `shikigami.<noun>.<verb>`; `tools/style/module-ownership.json` lists `Workspace` but no `Machine` root; the latest migration is `0042`, and MasterPlans 19 and 20 also plan migrations, so numbers are allocated at implementation time with `just new-migration`; Apple `container` 1.5.0 has `container network create|delete|inspect`; and `tests/workspace/run-apple.sh` builds `shikigami-workspace-prototype` through Nix, copies it into one guest and runs `run-linux.sh` there.

Relevant local decisions, discovered by scanning `docs/adr/` filenames and headings (the bundle is plain Markdown, not profile-governed): [ADR 0003](../adr/0003-a-seventh-package-keeps-one-off-agent-runs-light.md) for executable and package ownership; [ADR 0021](../adr/0021-operator-verbs-wrap-the-owning-library.md) for operator verbs; [ADR 0025](../adr/0025-capability-overlays-are-requests-for-additive-model-tools.md) for the exact durable-adapter exception the remote adapters extend; [ADR 0026](../adr/0026-outbound-sink-credentials-stay-opaque-and-http-policy-lives-at-the-process-boundary.md) for opaque credentials and process-boundary transport policy; [ADR 0027](../adr/0027-the-first-release-establishes-one-clean-durable-baseline.md) for why binding and snapshot codecs may change before v1; [ADR 0036](../adr/0036-external-agent-actions-require-fresh-exact-authorization.md) for the central fresh exact authorization that still precedes every bound command; [ADR 0047](../adr/0047-public-api-authentication-is-a-verifier-at-the-vertical-mount.md) for the replaceable-verifier shape the gateway follows; [ADR 0054](../adr/0054-execution-attempts-own-dispatch-fences-and-generation-wakes.md), [ADR 0055](../adr/0055-execution-drivers-rotate-around-accepted-work.md) and [ADR 0060](../adr/0060-safe-recovery-spends-new-attempts-and-retains-independent-receipts.md) for attempt fences, uncertainty and independent late receipts; [ADR 0063](../adr/0063-handoffs-establish-epochs-only-after-fences-and-versioned-owner-receipts.md) for fenced handoff and the Linux containment backend; [ADR 0066](../adr/0066-worker-commands-require-retained-scopes-and-fresh-exact-authority.md) for the rule that core owns wire types and the server must not depend on workers; [ADR 0071](../adr/0071-first-release-inspection-is-an-isolated-administrative-runtime.md) for bounded inspection; [ADR 0075](../adr/0075-service-composition-has-a-closed-reviewed-module-budget.md) for the module budget a new `Machine` root joins; [ADR 0080](../adr/0080-opaque-checked-values-do-not-expose-generic-construction.md), [ADR 0081](../adr/0081-validated-results-use-private-seals-and-public-read-views.md), [ADR 0085](../adr/0085-attempt-fencing-retains-its-owner-token-and-generation-scope.md), [ADR 0091](../adr/0091-operation-uncertainty-and-call-ordinals-retain-their-meanings.md) and [ADR 0094](../adr/0094-accounting-entities-use-allocated-identities-and-root-origin-receipts.md) for the value rules every new type follows; [ADR 0101](../adr/0101-process-intent-decoding-preserves-launch-and-receipt-uncertainty.md) for refusing corrupt retained facts inside the owning transaction; [ADR 0102](../adr/0102-workspaces-have-allocated-identities-beside-stable-origin-locators.md) for allocated identities beside locators; and [ADR 0109](../adr/0109-runtime-capacity-admission-shares-accepted-attempt-fences.md) for why a long-absent machine must not hold runtime capacity. The cross-repository standards are [the domain scalar standard](mori://shinzui/keiro-runtime-patterns/docs/architecture-domain-newtypes-and-typeids), [the vertical-slice guide](mori://shinzui/keiro-runtime-patterns/docs/architecture-vertical-slice-modules), [the cross-cutting allowlist](mori://shinzui/keiro-runtime-patterns/docs/architecture-cross-cutting-modules), [the Settei service standard](mori://shinzui/keiro-runtime-patterns/docs/config-settei-service-standard), [the test layout](mori://shinzui/keiro-runtime-patterns/docs/architecture-test-layout) and [the record patterns](mori://shinzui/haskell-jitsurei/docs/core-record-patterns). The containment backend remains `mori://systemd/systemd` (project-relative `man/systemd.exec.xml`; artifact URI pending) as plan 96 recorded. Each child repeats the subset it depends on.

Cross-plan decisions that deserve ADRs during implementation: the daemon is a physical executor with no durable bookkeeping and no central credential, and the central runtime keeps every reservation, epoch and receipt row (EP-1 and EP-3); machine identity is a machine-held Ed25519 key authenticated per session over a pinned TLS gateway, with enrollment an explicit two-sided act and revocation a registry fact checked at hello (EP-1); local policy is the enforcement point and the effective permission is the intersection of central grant and local policy, with every command bound to machine, workspace, assignment, epoch, operation and attempt (EP-2); absence is a durable queued state and a timeout is never a failure (EP-4); a transfer away from an unreachable machine starts a new workspace on an explicit base and leaves a pending fence that the old machine applies before any other exchange (EP-4); a platform declares its containment profile and an unqualified platform refuses process operations at both admission points (EP-2 and EP-4); and the daemon binary lives in `shikigami-workers` for the first delivery as a recorded weight cost (EP-1).


## Exec-Plan Registry

| # | Title | Path | Hard Deps | Soft Deps | Status |
|---|-------|------|-----------|-----------|--------|
| EP-1 | Enroll machines and hold outbound daemon sessions with revocable identities | [docs/plans/119-enroll-machines-and-hold-outbound-daemon-sessions-with-revocable-identities.md](../plans/119-enroll-machines-and-hold-outbound-daemon-sessions-with-revocable-identities.md) | None | None | Complete |
| EP-2 | Enforce local machine policy over typed bound commands with a retained ledger | [docs/plans/120-enforce-local-machine-policy-over-typed-bound-commands-with-a-retained-ledger.md](../plans/120-enforce-local-machine-policy-over-typed-bound-commands-with-a-retained-ledger.md) | EP-1 | None | Complete |
| EP-3 | Host workspace operations on the machine with local deadlines and retained receipts | [docs/plans/121-host-workspace-operations-on-the-machine-with-local-deadlines-and-retained-receipts.md](../plans/121-host-workspace-operations-on-the-machine-with-local-deadlines-and-retained-receipts.md) | EP-2 for the local-host backend and later milestones; none for the `Physical` extraction milestone | EP-4 (its own fixture driver speaks the protocol) | Complete |
| EP-4 | Place assignments on machines and relay durable commands with absence and partition fencing | [docs/plans/122-place-assignments-on-machines-and-relay-durable-commands-with-absence-and-partition-fencing.md](../plans/122-place-assignments-on-machines-and-relay-durable-commands-with-absence-and-partition-fencing.md) | EP-1 for M1–M2; EP-3's local-host backend milestone for M3 (real-use gate); EP-3 Complete for M4 | EP-2 (real refusals) | In Progress |
| EP-5 | Make machines observable to operators and qualify IR-20 across severable machines | [docs/plans/123-make-machines-observable-to-operators-and-qualify-ir-20-across-severable-machines.md](../plans/123-make-machines-observable-to-operators-and-qualify-ir-20-across-severable-machines.md) | EP-3, EP-4 | None | In Progress (M1–M2 done ahead of EP-4 M3; M3–M4 wait for EP-4 Complete) |

Status values: Not Started, In Progress, Complete, Cancelled. EP numbers identify rows
here; the linked ExecPlan file ids are 119–123. A whole-child reference is a start gate.
A milestone reference requires that milestone's accepted behavior, not the whole child.

- **EP-3's `Physical` extraction** refactors the stock supervisor and needs nothing from
  this initiative, so it may run at any time, including before EP-1.
- **EP-4 is split by milestone.**
  - M1 and M2 (the kernel site port, the command table, relay and settlement against an
    in-process fake daemon) start when EP-1 is Complete.
  - M3, the real-use gate, needs EP-3's local-host backend milestone.
  - M4 (supervised placement and the partition and reconnection cases against the
    contained daemon in a Linux guest) needs EP-3 Complete.
  - EP-4 is not Complete before M4 passes.


## Dependency Graph

```text
EP-1 (119) ---> EP-2 (120) ---> EP-3 (121) local-host backend --+--> EP-3 contained backend --+
   |                                                            |                             |
   +--> EP-4 (122) M1-M2 (site port, relay, fake daemon) -------+--> EP-4 M3 real-use gate     |
                                                                       |                       |
                                                                       +--> EP-4 M4 <----------+
                                                                                |
                                                          EP-3 + EP-4 Complete --> EP-5 (123)

EP-3 Physical extraction: no prerequisite; may run at any time.
```

Execution order:

1. EP-1.
2. EP-2 and EP-4 M1–M2, in either order.
3. EP-3's local-host backend milestone.
4. EP-4 M3, the real-use gate. This is the first point at which an operator uses the
   initiative for real.
5. EP-3's contained backend and the rest of EP-3.
6. EP-4 M4.
7. EP-5.

Hardening and the nine-case matrix come after the real-use gate, by the user's decision
of 2026-12-01.

Each child depends on another for a reason:

- **EP-2 needs EP-1.** EP-2 consumes EP-1's `CommandEnvelope`, `MachineOperation`,
  `OperationClass`, `MachineRefusal` and `MachineCommandId`.
- **EP-3's backends need EP-2.** They execute only an `AdmittedCommand`, and EP-2's
  ledger retains the receipts they produce.
- **EP-4 needs EP-1.** It enqueues commands into EP-1's registry and delivers them through
  EP-1's gateway. Its M1–M2 semantics are proven against an in-process fake daemon.
- **EP-4 M3 needs a real daemon on a real second machine.**
- **EP-4 M4 needs EP-3's contained backend.** That backend enforces a real local deadline
  and retains a real receipt under a severed network.
- **EP-5 needs EP-3 and EP-4.** It reads what real sessions and commands write.

The representative producer and consumer check is owned by EP-1 M3. A daemon enrolled in
one process authenticates to a gateway in another over TLS. It receives a `Welcome` with an
empty fence list, heartbeats, is revoked, and is refused on reconnection, and the registry
row shows each state.


## Integration Points

This section is the reconciled contract of 2026-12-01. It applies the three decisions recorded in the Decision Log ([ADR 0135](../adr/0135-machine-daemons-ship-as-a-pack-behind-a-kernel-workspace-site-port.md) and [ADR 0136](../adr/0136-a-machine-local-policy-is-the-local-operator-approvals-file.md)) and fixes every finding of the 2026-11-30 review. Where a child plan and this section disagree, this section wins and the child is wrong. Each item names the single owning child and its consumers.

**Where things live — fixed by ADR 0135, under the pack rules `just kernel-fitness` enforces (`shikigami-core/test/Shikigami/KernelBoundarySpec.hs`).**
- **Kernel additions.** The kernel gains no namespace. Its additions all sit under existing kernel roots, and EP-4 owns most of them: the workspace site port in `Shikigami.Workspace.Site`, the `site` fields, the new `FenceOutcome` constructor and handoff stage, and the non-central refusals. EP-1 owns the two `Role` constructors, the required-pack-key rule and the wire-type pack-SDK additions.
- **The pack.** Everything that knows what a machine is lives in the pack package `packs/machine-pack` (Cabal package `machine-pack`, module root `MachinePack`). It follows the Kikan binding's precedent (`packs/kikan-shikigami-binding` with its `intake` sublibrary). A package under `packs/` may not take the `shikigami-` prefix, may not ship an executable, and must have a test suite.
  - **Main library** (`MachinePack`, exporting `machinePack :: FlowPack`). It depends only on `shikigami-core:flow-sdk`, `shikigami-core:pack-sdk`, non-forbidden Hackage packages and the pack's own `protocol` sublibrary. It holds the admin verbs, the pack settings, the gauges, the registry and command stores (through the SDK's `Store`), and the site registration with its remote adapters.
  - **Sublibrary `machine-pack:protocol`** (`MachinePack.Types`, `MachinePack.Protocol`, `MachinePack.Bounds`). It has the same SDK-only rule, so the main library may depend on it.
  - **Sublibrary `machine-pack:gateway`** (`MachinePack.Gateway`, `MachinePack.Relay`). It may depend on `shikigami-core`, `shikigami-migrations`, `shikigami-workers`, `warp`, `warp-tls` and `wai-websockets`.
  - **Sublibrary `machine-pack:daemon`** (`MachinePack.Client`, `MachinePack.Policy`, `MachinePack.Ledger`, `MachinePack.Host`). It may depend on `shikigami-core`, `shikigami-core:local-host` and, from EP-3's contained backend onward, the worker package's physical modules.
  - The main library never depends on `gateway` or `daemon`.
  - `outOfCoreViolations` checks only the main library and a `bodies` sublibrary. EP-1 extends `KernelBoundarySpec` so that every sublibrary a pack's main library depends on is held to the main library's SDK-only rule. Without that, `protocol` could link `shikigami-core` unnoticed.
- **The pack SDK grows only for these.** Any kernel type that the main library or `protocol` needs and the SDKs do not export is a reviewed pack-SDK addition, listed by the child that first needs it. EP-1 adds nine: `Shikigami.Workspace.Value`, `Shikigami.WorkerSession.Transfer`, `Shikigami.Workspace.Provider`, `Shikigami.Workspace.Protocol`, `Shikigami.Workspace.GitTypes`, `Shikigami.Execution.Claim`, `Shikigami.Execution.AssignmentKey`, and the modules exporting `RuleName` and the instruction bundle, as plan 119 names them. EP-1 declares `LaunchInput` and `ProcessOutput` in `MachinePack.Protocol` exactly as plan 121 specifies them, so the wire never ships placeholders.
- **The distribution.** The executables live in the new library-less package `packs/machine-distribution`:
  - `shikigami-machine-gateway` and `shikigami-machine` (EP-1);
  - `shikigami-machine-admin`, the admin command composed with `[machinePack]` (EP-1);
  - `shikigami-machine-agent-run`, built with `agentRunRoleInfoWith [machinePack]` (EP-4 M3, for the local-operator real-use gate);
  - `shikigami-machine-worker`, built with `workerRoleInfoWith [machinePack]` (EP-4 M4).
  - `packs/kikan-shikigami/src-shared/Packs.hs` also lists `machinePack`, so the Kikan distribution's admin and worker know machines. EP-1 adds it to the list; EP-4 M4 exercises it.
- **Tables.** They live in `shikigami-migrations`, because no pack owns SQL. Migration names are allocated at implementation time with `just new-migration`; the manifest currently ends at `0055-repository-evidence-reads.sql`.
- **Roles.** Two constructors join the kernel's closed `Shikigami.App.Config.Role`, as `StreamConsumerRole` and `EventConsumerRole` did for the Kikan binding: `MachineGatewayRole` (binary `shikigami-machine-gateway`, required keys: database plus the pack's gateway settings) and `MachineDaemonRole` (binary `shikigami-machine`, no database). The pack's sublibraries own the `RoleInfo` for each.
- **Settings.** All machine settings are the pack's `PackSetting`s, not new `AppConfig` fields:
  - gateway: bind, port, certificate path, private key path, heartbeat seconds, maximum sessions
  - daemon: state directory, approvals path, gateway host, gateway port, pinned gateway fingerprint
- **Daemon start refusal.** The daemon refuses to start when `database.connection_string`, any `kafka.*` key or any `credentials.providers.*` key is set, and `--check-config` reports the same refusal. The dev shell exports `PG_CONNECTION_STRING`, and developers usually export `ANTHROPIC_API_KEY`, which `kernelEnvironmentBindings` maps to `credentials.providers.anthropic.api_key`. Daemon tests, the session check, the walk-through and `docs/operations/machines.md` unset every variable that maps to a forbidden key.
- **Required pack keys.** Pack settings are never required today. EP-1 makes the kernel treat a role's required pack key as supplied only when a composed pack supplied it.
- **Package metadata to update.** Register both packages in `cabal.project` and `docs/architecture/packages.md`; packs are not listed in `nix/qualification/cohort.json`. `warp-tls` and its dependency `tls-session-manager` are new to the solve, and `docs/dependency-cohort.md` records them.
- **Linux packaging.** `nix/qualification-package.nix` asserts the seven `shikigami-*` packages. Neither new package uses that prefix, so the assertion is unaffected. EP-3's contained-backend milestone owns the Nix attribute that builds `shikigami-machine` for `aarch64-linux` guests. EP-4 M4 owns the attributes for `shikigami-machine-gateway`, `shikigami-machine-worker` and `shikigami-machine-admin`, which bring `warp-tls` and `tls-session-manager` into the Nix build.
- **API baseline build list.** Once EP-1 adds `CliHelp` surfaces for two distribution executables, `just api-baseline` needs them built. EP-1 adds them to the build list the `Justfile` recipe uses.

**Machine vocabulary — EP-1 owns `MachinePack.Types`; all children consume it.**
- **Allocated identities.** `MachineId`, `EnrollmentOfferId`, `MachineSessionId` and `MachineCommandId`.
  - Each is a private newtype over `KindID`, with prefixes `shikigami_machine`, `shikigami_machine_enrollment`, `shikigami_machine_session` and `shikigami_machine_command`.
  - Each is minted as UUIDv7 only by its owning store or ledger, and is read only through checked parsers and text printers ([ADR 0080](../adr/0080-opaque-checked-values-do-not-expose-generic-construction.md), [ADR 0094](../adr/0094-accounting-entities-use-allocated-identities-and-root-origin-receipts.md)).
- **Machine identity values.**
  - `MachineName`: 1 to 64 lowercase letters, digits and hyphens.
  - `MachinePublicKey`: 32 bytes, checked.
  - `KeyFingerprint`: lowercase hex SHA-256 of the raw public key.
  - `EnrollmentCode`: opaque, with no `Show` and no JSON encoder.
- **Closed enumerations.**
  - `MachineStatus`: `Offered | AwaitingApproval | Enrolled | Revoked`.
  - `Platform`: `LinuxPlatform | DarwinPlatform | OtherPlatform`.
  - `ContainmentProfile`: `SystemdCgroupV2 !(WorkspaceCoordinate "process-properties") | NoProcessProfile`.
  - `ConnectionState`: `NeverConnected | Connected {since, session} | Disconnected {since, lastSession}`.
  - `OperationClass`: `ProvisionClass | ReadClass | EditClass | ProcessClass | GitClass | IntegrationClass | OwnershipClass | CleanupClass`.
  - `CeilingKind`: `ConcurrentCommands | ProcessSeconds | OutputBytes | DiskBytes`.
- **`PolicyRevision`.** A newtype over `WorkspaceCoordinate "machine-policy"`; it is not a type alias.
- **`MachineRefusal`.** Closed: `OutsidePolicy !OperationClass | WrongMachine | StaleEpoch | UnknownRepository | PrincipalNotApproved | UnqualifiedContainment | CeilingExceeded !CeilingKind | DeadlinePassed | MalformedCommand | MachineRevoked`.
  - EP-1 defines `PrincipalNotApproved` and `DeadlinePassed` now; EP-2 is the first to produce them.
  - Any later constructor is recorded here first, because EP-4 maps every refusal to a central command state.
  - No constructor name in `MachinePack.Types` or `MachinePack.Protocol` is reused by another type in either module. In particular, the refusal `UnqualifiedContainment` and the profile constructor `NoProcessProfile` are different names.

**Wire protocol — EP-1 owns `MachinePack.Protocol`; EP-2, EP-3 and EP-4 consume it.**
- **Frames.** `MachineFrame` is the closed sum `Hello | Challenge | Proof | Welcome | SessionRefused | Heartbeat | Command | Receipt | Ack | Fence | FenceApplied`.
  - Each frame is a JSON object with a `format` version, and unknown keys are refused, as `Shikigami.Workspace.Protocol` does.
  - `SessionRefused` is the frame constructor. `RefusedByMachine` is the outcome constructor. No other `Refused` constructor exists in the pack.
- **Bounds.**
  - Frames before authentication are at most 16 KiB.
  - Frames after authentication are at most 2 MiB, checked before parsing.
  - The bounded content of one receipt (read bytes, diff bytes, stdout and stderr prefixes) totals at most 1 MiB of raw bytes, carried base64-encoded, so a maximal receipt fits in one frame.
  - A ledger record is at most 2 MiB. One constant module, `MachinePack.Bounds`, defines all four numbers, and every child uses it.
- **`CommandEnvelope {commandId, binding :: CommandBinding, operation :: MachineOperation, deadline :: UTCTime, issuedAt :: UTCTime}`.**
- **`CommandBinding`.** Its fields are `machine :: MachineId`, `workspace :: WorkspaceRef`, `bindingDigest :: WorkspaceCoordinate "binding-digest"`, `repository :: RepositoryId`, `base :: Maybe (WorkspaceCoordinate "git-object")`, `assignment :: AssignmentKey`, `principal :: AgentName`, `owner :: AgentIdentity`, `epoch :: StateRevision "worker-owner"` and `origin :: CommandOrigin`. `CommandOrigin` is closed:
  - `ToolDispatch {operationId, attemptId, claimOwner :: ClaimOwner, generation :: StateRevision "execution-attempt"}` for commands issued by a dispatched tool;
  - `SiteControl {operationId}` for provisioning, fencing, write admission and cleanup issued by the central workspace host, which have no dispatch context.
  - The command's convergence key is its origin: `(operationId, attemptId)` for a dispatch and `operationId` for a control command. The agent's declared name is `principal`, the key the approvals file is written in; `owner` is its resolved identity.
- **`MachineOperation`.** Closed: `Provision !BaseSelector`, `ReadFile`, `ListFiles`, `ReplaceFile !Replacement`, `LaunchProcess !RuleName !LaunchInput`, `ObserveProcess`, `CancelProcess`, `GitStatus`, `GitDiff`, `GitCommit`, `Integrate !(NonEmpty WorkspaceRef)`, `FenceOwner !TransferIntent`, `AdmitWrite`, `Cleanup`. The function `operationClass` is total.
- **The machine resolves the base.** For a machine site, the central host holds none of the repository's objects and cannot resolve a base.
  - `Provision` carries a `BaseSelector`: the text of the approvals entry's `base`, either a commit or a reference.
  - The machine resolves the selector in its own object store and returns the commit in the `Provisioned` receipt.
  - The central binding records that commit. EP-4 defines how the binding digest covers it.
  - `Provisioned` also carries the workspace's instruction bundle (`AGENTS.md` and its relatives, under the existing instruction bounds), because only the machine can read it. The central admission snapshot and `FileReceipt.instructionDigest` use it.
  - Every later command carries `base = Just commit`; only `Provision` carries `Nothing`.
  - `RuleName` is the approvals file's rule name. EP-3 defines `LaunchInput` and gives it no program or argv field.
- **`ReceiptEnvelope {commandId, binding, outcome :: MachineOutcome}`.**
- **`MachineOutcome`.** Closed: `Provisioned`, `FileRead`, `FilesListed`, `FileReplaced !FileReceipt`, `ProcessObserved !ProcessView !ProcessOutput` (EP-3 defines `ProcessOutput`, the bounded stdout and stderr prefixes), `GitObserved`, `GitCommitted`, `Integrated`, `Fenced !FenceOutcome`, `WriteAdmitted`, `CleanedUp`, `RefusedByMachine !MachineRefusal`, `Unresolved`.
- **`FenceEnvelope {workspace :: WorkspaceRef, fencedBelow :: StateRevision "worker-owner", transfer :: OperationId}`.**
  - A machine retains, for each workspace, the greatest `fencedBelow` it has applied.
  - A command whose `epoch` is below that value is refused with `StaleEpoch`.
  - The retained value is the successor's epoch, not the former one.
- **`OutputPrefix.bytes`** is `BoundedContent`, the pack's base64-carried bounded byte type, in both plan 119 and plan 121.
- **Reused payload types.** Payloads reuse `Shikigami.Workspace.Provider.Replacement` and `FileReceipt`, `Shikigami.Workspace.Protocol.ProcessView`, `Shikigami.Workspace.Process.ProcessReceipt`, `Shikigami.Workspace.GitTypes` and `Shikigami.WorkerSession.Transfer.TransferIntent` and `FenceOutcome`. No child defines a second edit, process, Git or fence vocabulary.

**Sessions — EP-1 owns; EP-4 extends.**
- **The signed message.** It is domain-separated: the ASCII label `shikigami-machine-session/1`, a zero byte, the 32-byte server nonce, the machine id text (or, when enrolling, the offer id text), a zero byte, and the SHA-256 of the gateway's DER certificate.
- **Exchange order.** `Hello` carries the public key, plus either the machine id or, for enrollment, the offer id. The gateway verifies the `Proof` against that key, and only then compares the key's fingerprint with the registry. The gateway always answers `Challenge` with a fresh nonce. It reads and changes registry state only after a valid `Proof`.
- **What is decided after `Proof`.**
  - Claiming an enrollment offer.
  - Checking for revocation.
  - Revealing the specific refusal reason (`Revoked`, `AwaitingApproval`, unknown key). Before a valid proof, every failure is the same `SessionRefused NotAccepted`.
- **One session per machine.** `recordSessionOpenedTx` opens the new session and closes any open session for the same machine, with reason `Superseded`, in one transaction. A gateway instance closes a socket whose session row is closed; it checks at every heartbeat and before every delivery. Delivery is conditional on the command's machine's current open session.
- **The callback record.** `MachineSessionHandler {onSessionOpened :: MachineSessionId -> IO (), onCommand :: CommandEnvelope -> IO (), onFence :: FenceEnvelope -> IO (), onAck :: MachineCommandId -> IO ()}`. `onSessionOpened` runs after the `Welcome` fences are applied; EP-3 resends unacknowledged receipts from it.
  - The callbacks are non-blocking: they record and enqueue, they do not execute.
  - The client exposes `sendReceipt :: ReceiptEnvelope -> IO ()`. Receipts queue until a session exists.
  - EP-1 supplies a handler that refuses every command with `RefusedByMachine MalformedCommand`. EP-2 and EP-3 replace it.

**Machine registry and commands — EP-1 owns the registry; EP-4 owns commands and fences.**
- **EP-1's migration** creates three tables:
  - `shikigami.machines`: id, name, status, key fingerprint, public key, platform, containment profile, policy revision, and enrolled and revoked timestamps.
  - `shikigami.machine_enrollments`: offer id, name, hashed code, expiry, approving operator and resulting machine.
  - `shikigami.machine_sessions`: id, machine, opened and closed timestamps, close reason and gateway instance, with a partial unique index on one open session per machine.
- **`MachinePack.Store`** exposes `offerEnrollmentTx`, `claimEnrollmentTx`, `approveMachineTx`, `revokeMachineTx`, `recordSessionOpenedTx`, `recordSessionClosedTx`, `sessionIsOpenTx`, `inspectMachineTx` and `inspectMachinePageTx`. Its typed readers refuse a corrupt row inside the transaction ([ADR 0101](../adr/0101-process-intent-decoding-preserves-launch-and-receipt-uncertainty.md)). Every change is a conditional transition, and `Revoked` is terminal.
- **EP-4's migration** adds two tables:
  - `shikigami.machine_commands`: command id, machine, session delivered on, an `origin_key` derived from `CommandOrigin`, a central-only `routing` value (which central owner publishes a late receipt, needed by the local-operator tier), the envelope, a `request_digest` over binding and operation only, state, receipt, refusal, and timestamps; unique on `origin_key`.
  - `shikigami.machine_fences`: workspace, machine, fenced-below epoch, transfer operation, recorded and applied timestamps.
- **Command store functions.** EP-4 adds `enqueueCommandTx`, `deliverableCommandsTx`, `markDeliveredTx`, `settleCommandTx`, `supersedeCommandsTx`, `recordPendingFenceTx` and `markFenceAppliedTx`.
- **Convergence.** `enqueueCommandTx` converges on the origin key.
  - The first enqueue wins. A later enqueue whose `request_digest` is equal returns the existing command, together with its original id, deadline and `issuedAt`.
  - A different digest is a typed conflict.
  - So a redelivered dispatch always converges, even though it builds a fresh envelope.
- **Command states.** Closed `CommandState`: `CommandQueued | CommandDelivered | CommandSettled | CommandRefused | CommandUnresolved | CommandSuperseded`. The prefix keeps every constructor distinct from `MachineOutcome` and `MachineFrame`; prose below uses the short names.
  - Nothing moves a command to a failed state on time alone.
  - `Revoked` machines refuse new enqueues and retries. Their retained `Unresolved` commands stay inspectable.
- **Redelivery.** On every new session, the gateway re-sends that machine's unsettled commands, both `Queued` and `Delivered`, in enqueue order. The daemon converges through its ledger:
  - a known command with a receipt resends the receipt;
  - a known command without a receipt is in progress or recovering, so the duplicate is ignored;
  - an unknown command goes through admission.
  - The net effect is that delivery is at-least-once and execution is at-most-once per command id.
- **Wakes and query load.**
  - Each gateway instance holds one `LISTEN shikigami_machine_commands` connection. On a notification, or on a 5-second fallback, it runs one `deliverableCommandsTx` per connected machine.
  - A waiting remote adapter wakes on the same channel, with a 2-second fallback query.
  - No loop polls faster than these bounds.

**Local policy, admission and ledger — EP-2 owns; EP-3 and EP-5 consume (ADR 0136).**
- **The approvals file is the policy.**
  - `schema/LocalOperator.dhall` gains an optional `machine` field: `{ containment : < NoProcessTools | SystemdProcess : { properties : Text, identities : { first : Natural, count : Natural } } >, ceilings : { concurrentCommands : Natural, processSeconds : Natural, outputBytes : Natural, diskBytes : Natural } }`.
  - The field is added to `Approvals.default` as `None`.
  - `Shikigami.Trust.LocalOperator.Approvals` decodes it in the kernel, because the schema file is a kernel surface.
  - This is a reviewed `DhallSchema` re-pin with a new corpus file.
- **`MachinePack.Policy`** builds `MachinePolicy` from `LocalApprovals`. It refuses a file with no `machine` section. It computes `policyRevision :: MachinePolicy -> PolicyRevision` as a versioned digest of the decoded value.
- **Capability to class.**
  - `workspace.read` allows `ReadClass`.
  - `workspace.edit` allows `EditClass`.
  - `workspace.git` allows `GitClass` and, when every named workspace is on this machine, `IntegrationClass`.
  - `workspace.exec` allows `ProcessClass`, restricted to the entry's named rules.
  - Provision, ownership and cleanup are allowed when any of the four classes is.
- **The single admission signature.** `admitCommand :: MachinePolicy -> AdmissionState -> UTCTime -> CommandEnvelope -> Either MachineRefusal AdmittedCommand`, where `AdmissionState {machine :: MachineId, fences :: FenceView, inFlight :: Natural, provisioned :: Map WorkspaceRef (WorkspaceCoordinate "git-object")}`. It is pure and total.
  - `inFlight` counts every admitted command of any class whose receipt is not yet written.
  - `provisioned` is the ledger's record of each workspace provisioned here and the commit it was provisioned at.
- **Check order.** The first failing check names the refusal ([ADR 0139](../adr/0139-a-machine-admits-a-command-only-within-the-intersection-of-its-binding-and-its-approvals-file.md)):
  1. malformed envelope: `MalformedCommand`
  2. deadline at or before now: `DeadlinePassed`
  3. machine is not this one: `WrongMachine`
  4. epoch below the workspace fence: `StaleEpoch`. One exception: a `FenceOwner` whose transfer operation id equals the one that set the retained fence is admitted, and the host answers it from the ledger with the retained outcome. A retried fence from a new attempt therefore converges.
  5. `UnknownRepository` in three cases: the repository is not hosted; or for `Provision`, the selector is neither the approvals entry's `base` text nor an exact commit (an exact commit is the explicit base of a partition successor; the host then refuses it with `UnknownRepository` unless the commit is in the local object store and reachable from the entry's `base`); or for any other command, the workspace is not in `provisioned`, its base differs from the recorded commit, or an `Integrate` names a workspace not in `provisioned`
  6. no approval entry for `principal` on that repository: `PrincipalNotApproved`
  7. class not allowed by that entry's capabilities: `OutsidePolicy class`
  8. process class while containment is `NoProcessTools`: `UnqualifiedContainment`
  9. process rule not named by the entry: `OutsidePolicy ProcessClass`
  10. ceilings: `CeilingExceeded kind`. `inFlight` is compared with `concurrentCommands` only for work operations (`Provision`, `ReadFile`, `ListFiles`, `ReplaceFile`, `LaunchProcess`, Git operations, `Integrate`). Control operations (`ObserveProcess`, `CancelProcess`, `FenceOwner`, `AdmitWrite`, `Cleanup`) are never refused for concurrency, because they free capacity or protect ownership. `diskBytes` is checked by the host when it provisions. For `LaunchProcess`, `LaunchInput.seconds` must not exceed the smaller of the rule's deadline and `processSeconds`, and `LaunchInput.outputBytes` the smaller of the rule's output limit and `outputBytes`.
- **Sealed result.** `AdmittedCommand` is sealed with a public read view ([ADR 0081](../adr/0081-validated-results-use-private-seals-and-public-read-views.md)). EP-3 executes only an `AdmittedCommand`.
- **Identity and ledger.** EP-1 owns `MachinePack.Identity`: the private key, machine id and gateway pin, written at enrollment with fsync and atomic rename. EP-2's `MachinePack.Ledger` retains, under the same state directory, with fsync and atomic rename:
  - for each workspace, the greatest applied `fencedBelow` and the provisioned commit;
  - for each command id: the admitted envelope, the receipt and the acknowledgement marker.
- **Reload.** EP-2 owns `shikigami-machine reload`, which re-reads the approvals file and changes the policy revision. EP-1's client exposes `endSession :: MachineClient -> IO ()`, so a reload can end the session and the next `Hello` reports the new revision.
- **Recovery.** `recoverLedger` refuses to start on a corrupt record instead of treating it as absent.

**Machine host — EP-3 owns `MachinePack.Host`; EP-4 consumes it through the protocol.**
- **Signature.** `executeAdmitted :: HostEnv -> AdmittedCommand -> IO MachineOutcome` runs on a bounded pool sized by `ceilings.concurrentCommands`.
- **Settle before send.** The host writes the receipt to the ledger, then calls `sendReceipt`. From `onSessionOpened` it resends each receipt that is not yet acknowledged. EP-3 is the only owner of resending; EP-2's ledger only retains receipts and answers duplicate commands.
- **The local-host backend** comes first and runs on every platform. It is built on `shikigami-core:local-host` ([ADR 0125](../adr/0125-host-process-adapters-live-in-a-public-local-host-sublibrary.md)):
  - provisioning makes a worktree on a run branch at the approved base, from the approved repository's object store only, and never reads the working tree;
  - it serves read, list and replace, Git status, diff and commit, fence and cleanup;
  - a process operation is refused, already at admission.
- **The contained backend** comes second and is Linux-only. It is selected when containment is `SystemdProcess`:
  - It runs the steps already in `ContainedFile`, `GitObjects`, `GitCapture`, `Systemd`, `Collector`, `Provision` and `Allocation`, behind `Shikigami.Workspace.Physical` in a public `shikigami-workers:physical` sublibrary (source under `shikigami-workers/physical/`).
  - That module takes explicit inputs and no `AppEnv`, pool or transaction.
  - The stock supervisor is refactored to call `Physical`, and its suites and the plan 96 native matrix must pass unchanged.
  - The local deadline is enforced by the existing absolute-deadline guard and `RuntimeMaxSec`. `CancelProcess` settles whole cgroups.
- **Fencing a connected machine.** `FenceOwner` first settles every running process cgroup in the workspace, then writes the fence to the ledger, then answers `Fenced (FencedAndSettled proof)`.
- **Ledger-only fence.** A fence that arrives in `Welcome` or as a `Fence` frame is applied to the ledger before any other frame is handled.

**Workspace site port and the kernel's side — EP-4 owns (ADR 0135).**
- **Site values in `Shikigami.Workspace.Site`.**
  - `WorkspaceSite` is closed: `CentralSite | PackSite !SiteProvider !SiteTarget`. `SiteProvider` is a checked name such as `machines`; `SiteTarget` is checked text, here a `MachineName`.
  - `WorkspaceGrant.site` defaults to `CentralSite` and is omitted in encoding when it has that value.
  - `WorkspaceBinding.site` and the admission snapshot carry the site additively ([ADR 0011](../adr/0011-defaulted-agent-fields-preserve-journal-codec-compatibility.md), [ADR 0133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)).
  - A binding with the default site keeps today's exact JSON and digest. A golden test proves it.
  - `WorkspaceRepository.source` is not retyped.
- **Registration.** `FlowPack.workspaceSites :: [WorkspaceSiteRegistration]`, where `WorkspaceSiteRegistration {provider :: SiteProvider, hostFor :: SiteContext -> SiteTarget -> IO (Either Text SiteHost)}` and `SiteHost` carries the `WorkspaceHost`, the durable adapters and a transfer route for that target.
  - `FlowPack` is pinned by the `flow-sdk` surface, so this is a `flow-sdk` re-pin. Every existing pack gains `workspaceSites = []`.
  - `WorkspaceGrant` has no encoder today and `WorkspaceBinding` derives its codecs generically. Both need hand-written codecs that omit a default `site`.
  - The local-operator tier has no `WorkspaceGrant`. Its site comes from `--site` on `shikigami-agent-run` and `shikigami-local grant`, and a non-central site enters the grant digest only when present.
- **Selection.** `Shikigami.Workspace.ConfiguredHost` (worker) and `Shikigami.Agent.Trust` (local-operator `shikigami-agent-run`) both resolve a non-central site through the composed registrations. Before anything is reserved, selection refuses in these cases:
  - an unregistered provider;
  - a machine that is not `Enrolled`;
  - a process adapter on a machine whose profile is `NoProcessProfile`;
  - a declared tool ([ADR 0127](../adr/0127-declared-tools-carry-their-authority-and-reach-each-host-through-one-decision.md)) or a coding-agent worker ([ADR 0126](../adr/0126-coding-agents-are-durable-workers-and-batch-qualification-is-tier-scoped.md)) on a non-central site;
  - a repository-evidence read ([ADR 0134](../adr/0134-durable-flows-read-repository-evidence-at-an-admitted-commit.md)) for a repository whose grant site is not central.
- **The site in the local-operator tier.** It is part of what the operator confirms: a stored grant for the central site does not cover a machine site.
- **Pack-SDK additions.** These are reviewed re-pins of `pack-sdk`: `WorkspaceSiteRegistration` and what it carries, the workspace receipt stores, and `recordIndependentToolReceipt`, so that the pack settles receipts through the same checks `publishProcessReceipt` performs. Only the main library and the `protocol` sublibrary need SDK additions. The `gateway` and `daemon` sublibraries depend on `shikigami-core` directly, so `MachinePack.Policy`, `.Ledger` and `.Host` need none. Each child lists the additions it makes.

**Durable relay and settlement — EP-4 owns `MachinePack.Site` and `MachinePack.Relay`; EP-5 reads.**
- **The remote adapter.** It reserves centrally exactly as its local counterpart does. It enqueues one envelope through `enqueueCommandTx` and waits up to its configured `waitSeconds` for a receipt.
- **On timeout.** It throws, so the executor keeps the uncertain-effect reservation and the local finalizer releases the capacity permit ([ADR 0109](../adr/0109-runtime-capacity-admission-shares-accepted-attempt-fences.md)). Root usage stays held.
- **On `Receipt`.** The gateway records the receipt through the owning store and the execution owner, then sends `Ack`.
  - The `gateway` sublibrary may depend on `shikigami-workers`, as the Kikan binding's `intake` does. Settlement reuses `publishProcessReceipt`, `publishFileReceipt` and `publishGitReceipt`, or functions extracted from them, and never duplicates their checks.
  - The gateway refuses any receipt whose outcome is `Fenced (SupersededAcrossPartition _)`. Only the central runtime constructs that outcome.
- **Integration.** `Integrate` is sent only when the integration workspace and every worker binding it names share one machine. Otherwise it is refused before anything is reserved.

**Partition transfer — EP-4 owns; EP-2 and EP-3 apply the fence.**
- **A new outcome.** `Shikigami.WorkerSession.Transfer.FenceOutcome` gains `SupersededAcrossPartition !PartitionProof`.
  - The proof names the pending fence, the explicit approved base and the successor's new workspace.
  - Every consumer of `FenceOutcome` handles it, and none treats it as `FencedAndSettled`.
  - It is an additive durable-wire change.
- **A connected machine.** The fence is a `FenceOwner` command. Its outcome follows [ADR 0063](../adr/0063-handoffs-establish-epochs-only-after-fences-and-versioned-owner-receipts.md) unchanged.
- **A disconnected machine.**
  - The coordinator or operator must supply an explicit approved base, through the pack verb `machines relocate`. The fingerprinted `TransferIntent` is not changed. EP-4 owns the verb, its `machine_relocations` table, which joins EP-4's migration, and the `machines.relay.*` pack settings (adapter wait seconds and fallback intervals).
  - If the successor is on a machine site, its `Provision` carries the explicit base as an exact commit. Admission check 5 accepts it, and the host provisions only if the commit is in its object store and reachable from the approvals entry's `base`. Otherwise it answers `RefusedByMachine UnknownRepository`.
  - The successor is established through a new `HandoffStage` and a `HandoffProof` that accepts either an ADR 0063 fence proof or a `PartitionProof`. Both are additions to `Shikigami.WorkerSession`, owned by EP-4, and every handoff consumer handles the new stage.
  - The successor is allocated a new binding on its own site.
  - The old binding is frozen through `freezeWorkspaceTx`, a `machine_fences` row records the pending fence, and queued commands under the old epoch become `Superseded`.
  - `Welcome` carries every pending fence, and the daemon answers `FenceApplied` before anything else is exchanged.
- **Late results.** They settle only the former attempt's accounting ([ADR 0060](../adr/0060-safe-recovery-spends-new-attempts-and-retains-independent-receipts.md)).

**Operator surface and metrics — EP-1 owns the enrollment verbs; EP-5 owns inspection and metrics.**
- **EP-1's verbs.** EP-1 adds `machines offer|approve|revoke --json` as pack admin verbs, which wrap `MachinePack.Store` ([ADR 0021](../adr/0021-operator-verbs-wrap-the-owning-library.md)), and the daemon's `shikigami-machine enroll|run`.
- **EP-5's additions.**
  - `machines list|inspect --json`.
  - The daemon's `status|check-policy --json`.
  - Pack gauges and counters: sessions, commands, receipts, refusals by `operation.class` and `refusal.kind`, the count of disconnected enrolled machines, and the age of the oldest one. A per-machine age is read through `machines list`, not exported as a metric. They are recorded through `PackGauge` and `PackMetrics`, with no machine name, identifier or path as an attribute.
- Pack admin verbs are not pinned by any current baseline surface. EP-1 adds a provisional `CliHelp` entry for `shikigami-machine-admin` and one for `shikigami-machine`.
- **Health probes.** Neither probe changes ([ADR 0020](../adr/0020-readiness-covers-only-what-restarting-can-fix.md)).

**Shared files — each child owns its additions; serialize edits.**
- **The shared files.**
  - `Shikigami.App.Config.Role`
  - `Shikigami.Flow.Pack.FlowPack`
  - `Shikigami.Pack.Sdk` and its golden export list
  - `schema/LocalOperator.dhall` and its corpus
  - `cabal.project`
  - the Nix cohort and lock
  - `packs/kikan-shikigami/src-shared/Packs.hs`
  - `packs/machine-distribution/machine-distribution.cabal`
  - the migration manifest
  - `tools/style/module-ownership.json`
- **Who adds what.**
  - EP-1: the pack, the roles, the registry migration and the distribution entries.
  - EP-2: the `machine` schema field.
  - EP-3: `Physical`.
  - EP-4: the site port, the SDK additions, the command migration and the fence outcome.
  - EP-5: the inspection verbs and metrics.
- **Checks every child runs.** `just haskell-conventions`, `just domain-value-types`, `just kernel-fitness`, `just api-baseline`, `just keiro-gate` and `cabal test` for every prior consumer.
- **Workflow bodies.** No child changes a declared workflow body. If a patch ever becomes necessary, follow [workflow versioning](../workflow-versioning.md).

**Initiative ADRs — written by the child that makes the decision.**
- EP-1: the thin daemon with no central credential, and machine identity and session binding.
- EP-2: the intersection rule and command binding, extending ADR 0136. The same ADR records that a platform without a qualified profile refuses process operations at both admission points; EP-4 adds the central half to that record.
- EP-4: absence as a queued state, a timeout is never a failure, and partition transfer to a new workspace on an explicit base.
- EP-5 cites them and writes none of them.

**Acceptance ownership.**
- **Real-use gate.** This MasterPlan's added gate, owned by EP-4 milestone 3: one real declared agent, run by `shikigami-agent-run` under the local-operator tier on the operator's Mac, completes an edit and a commit in a workspace on a second real machine (a Mac, with the local-host backend) through the daemon, and the commit exists only there.
- **IR-20 acceptance 1** (enroll, edit, validate, commit, exact artifacts) is built by EP-1, EP-3 and EP-4.
- **IR-20 acceptance 2** (local policy forbids a centrally allowed operation; a forged wider command is refused the same way) belongs to EP-2.
- **IR-20 acceptance 3** (a compromised-runtime fixture cannot read outside the repository, cannot obtain a shell, and cannot use one machine's identity on another) is built by EP-1 for session binding and by EP-2 for command binding and principal approval.
- **IR-20 acceptance 4** (sever during a command; the local deadline holds; the command is unresolved, not failed; reconnecting settles it once) is built by EP-3 and EP-4.
- **IR-20 acceptance 5** (transfer during a partition; the former machine's writes are refused; late results cannot complete) is built by EP-4 with EP-2's ledger.
- **IR-20 acceptance 6** (restart the daemon and the central worker at each side of an accepted operation) is built by EP-3 and EP-4.
- **IR-20 acceptance 7** (revoke; new commands and retries are refused; uncertain outcomes stay inspectable) is built by EP-1 and EP-4.
- **IR-20 acceptance 8** (no qualified profile refuses process tools at both admission points) is built by EP-2 and EP-4.
- **IR-20 acceptance 9** (an uncommitted file is neither read nor sent) belongs to EP-3.
- **Demonstration.** EP-5 demonstrates all nine IR-20 cases together, after the real-use gate.


## Progress

2026-12-01: EP-1 (`cd8aa59d`) and EP-2 (`89444912`) are Complete. The session check passes
between two processes, and an enrolled daemon admits, refuses and retains commands under its
approvals file (ADR 0139). EP-4 M1 is done: the kernel workspace-site port exists, a
central binding keeps its bytes and digest, and both roots refuse an unserved site before
anything is reserved. EP-4 M2 is done: the relay check passes against an in-process fake daemon. EP-3 M1 is
done: the daemon executes admitted provisioning, reads, edits and Git in private worktrees,
retaining each receipt before sending it. The EP-4 M3 real-use gate was rehearsed on one
Mac. Loopback stood in for the second Mac, and a scripted endpoint for the model. The
rehearsal found five defects across plans 119, 121 and 122, and each is fixed with a test.
The gate itself, run on two real Macs with a real model, is the operator's next action. On 2026-12-02 EP-3 M2 was done: the physical workspace steps are in the database-free sublibrary `shikigami-workers:physical`, and the Linux qualification passes again (10, 13 and 22 cases). It had not built since the Kikan authority moved into the binding pack. The repair added the Kikan supervisor, the packs and `shikigami-machine` to the frozen Nix cohort. On 2026-12-03 EP-3 was Complete (`50ff26f6`). The contained backend passes the Linux qualification (8 cases) and the existing matrices still pass (10, 13 and 22). A local-operator run on the Mac used a contained Linux machine through the gateway. It edited, ran approved rules in the image and committed only on the machine. That rehearsal and the qualification found eight contained-backend defects and four more across the relay, the site and enrollment, each fixed with a test. EP-4 M4 can start, and the operator's two-Mac gate (EP-4 M3) is still open. On 2026-12-03 EP-4 M4 was done.
- Assignments are placed on a machine, and a transfer reaches a connected machine as a fence.
- A transfer away from an absent machine relocates the successor to a new workspace at an operator's explicit base (ADR 0141).
- A fence recorded during a session reaches the machine at once.
- The central executables build for `aarch64-linux`.
- Plan 122's native relay cases moved to plan 123's matrix, because Apple `container` has no network-disconnect verb.

On 2026-12-03 EP-5 Milestones 1 and 2 were done (`0fad14a5`, `47fcf8ea`), ahead of EP-4 M3:
- Operators page through machines and inspect one machine's outstanding work with `machines list|inspect`. `inspect --fail-when-disconnected` exits 2 for a check that pages someone.
- On the machine, `shikigami-machine status` and `check-policy` read the daemon's state and validate an approvals file without connecting.
- The pack samples eight gauges, and the gateway counts sessions, receipts and refusals, all with closed labels. The operations guide, the configuration guide and CAP-39 document the capability.

EP-5 Milestones 3 and 4, the three-guest matrix, wait for EP-4 to be Complete.

EP-4 is Complete once the operator's two-Mac gate passes. The reconciliation
at `b3cb6342` answered the three open decisions of the 2026-11-30 review (Decision Log,
2026-12-01); ADRs 0135 and 0136 record them, and Integration Points and plans 119–123 were
revised for every finding. Cross-plan gates:

- [x] Pre-start reconciliation (owner: this MasterPlan, before EP-1). The decisions are
  recorded, ADRs 0135 and 0136 exist, and the contract and children are revised. The first
  fresh review (2026-12-01) requested changes, and the four blocking items were fixed. The
  re-review recorded `approved` on 2026-12-01 (see `provenance.reviews`). Two items remain
  for later children:
  - EP-3 M1 must implement and test the host's `diskBytes` check at provisioning, which the
    contract and plan 120 assign to it.
  - EP-3 M3 must confirm whether building `shikigami-machine` already brings `warp-tls` and
    `tls-session-manager` into the Nix build through `machine-pack`. As landed in EP-1, only
    `machine-pack:gateway` depends on them. The daemon's `machine-pack:daemon` and the main
    library do not. Answered 2026-12-02: the regenerated cohort, rooted at `exe:shikigami-machine`,
    has `tls`, `websockets` and `wai-websockets` but neither `warp-tls` nor
    `tls-session-manager`, so the daemon's Nix build needs neither.
- [x] Session check (EP-1 M3, 2026-12-01). A daemon in one process enrolls and authenticates to a
  gateway in another process over TLS. It receives a `Welcome` with an empty fence list,
  heartbeats, is revoked, and is refused on reconnection, and the registry shows each
  state.
- [x] Relay check (EP-4 M2, 2026-12-01). A remote edit adapter enqueues a bound command, and an
  in-process fake daemon returns a receipt. The execution settles once through
  `recordIndependentToolReceipt`, and a redelivered dispatch, with a fresh envelope,
  converges on the same command. `MachinePack.RelaySpec` (12 cases) proves the command,
  delivery, receipt and wake half. Publication through the shared `publishToolResult` is
  proven only at its boundary there. Its first end-to-end run into a real uncertain attempt
  is the real-use gate below (plan 122, Decision Log).
- [ ] Real-use gate (EP-4 M3). A real declared agent, run by `shikigami-agent-run` under
  the local-operator tier, completes an edit and a commit on a second real machine through
  the daemon.
- [ ] Integrated IR-20 acceptance (EP-5). All nine acceptance cases pass on at least two
  disposable Apple containers behind a severable network. The request's lifecycle is set
  to completed, with evidence under `docs/evidence/plan-123/`.


## Status and relevance audit — 2026-11-12

All five Not Started statuses are correct. There are no `Shikigami.Machine`
implementation modules, machine roles in the worker package, machine tables in
the migration manifest, or `tests/workspace/run-machines-apple.sh` qualification
runner. The existing supervisor and Apple-container fixtures deliver the local
workspace substrate, not enrolled remote sessions, local machine policy or
partition fencing. No completed machine milestone was found to mark off.

IR-20 remains relevant if operators need work to execute on separately owned or
intermittently connected machines. It is an optional deployment expansion for
the current single-host runtime, and no incomplete initiative in this audit
requires it to finish. Recommend keeping it behind current execution correctness,
service composition and local delivery qualification until a remote-machine
deployment is selected. Its missing implementation is real; high progress in
other plans is not evidence of IR-20 completion or irrelevance.

The new [IR-22](../improvement-requests/attest-workspace-run-outcomes-in-run-status.md)
and [IR-23](../improvement-requests/publish-workspace-commits-to-the-source-repository.md)
do not depend on remote enrollment. IR-23 explicitly distinguishes publication
from placement; this plan's receipt/commit identities do not make a private commit
retrievable centrally. Keep those requests separately owned rather than silently
adding publication or cross-machine artifact transport to these children.

The research paragraph above is the historical `88926307` snapshot. The current
migration manifest ends at `0049-recurring-mandates.sql`, not `0042`; allocate
new migration names only at implementation. Recheck dependency APIs/releases
through Mori before implementing the proposed transport; this status audit
selects no transport dependency or bound. No container or runtime acceptance
was rerun.

## Refresh and review — 2026-11-30

Checked at `4ff64c81`, 177 commits after the previous audit. The MasterPlan and
plans 119–123 were read in full and their cited files, symbols, recipes and
fixture modes were checked against the working tree. No build, suite or
container was run. Verdict: changes-requested. Nothing here is implemented; this
section replaces neither the Decision Log nor the children, and the children
were deliberately not edited (see the Decision Log entry of the same date).

### Status

All five Not Started statuses remain correct. There is still no
`Shikigami.Machine` module, machine role, machine table,
`shikigami-server/src/Shikigami/Server/Command/Machines.hs`,
`docs/operations/machines.md` or `tests/workspace/run-machines-apple.sh`. IR-20
is still `proposed`. Most cited symbols survive unchanged: every `Workspace`
store function, `publishProcessReceipt`, `publishFileReceipt`,
`publishGitReceipt`, `recordIndependentToolReceipt`,
`markExpiredExecutionAttemptUncertain`, `publishExecutionWake`,
`reconcileExecutionControlAttempt`, `DispatchContext`, `DurableAdapter`,
`configuredWorkspaceHostFor`, `workerRoles`, the `Role` sum with
`roleRequiredKeys`, `roleBinary`, `defaultHealthPort` and `missingRequirements`
in `shikigami-core/src/Shikigami/App/Config.hs`, `RoleInfo` in
`Shikigami.App.Role`, the three `run-apple.sh` modes plan 121 reruns, and every
`just` recipe the children name.

### What changed under the plan

The kernel boundary now exists and `Machine` is outside it.
[ADR 0129](../adr/0129-the-kernel-owns-primitives-and-use-cases-ship-as-declarations-or-packs.md)
closes the list of namespaces under `shikigami-core/src/Shikigami/` (the `kernel`
section of `tools/style/module-ownership.json`); the list only shrinks, and a
genuine new primitive needs an ADR and a `kernel` entry. `just kernel-fitness`
fails on an unclassified namespace. Plans 119, 120 and 122 create
`Shikigami.Machine.{Types,Protocol,Store,Settings,Policy,Relay}` in core and add
`Machine` only to `domainRoots`, which is no longer sufficient. This is open
decision 1 below.

Core is split into a private `library internal` and a public library that
re-exports a pinned set. A new core module must be listed in both, and the
`core-exposed-modules` surface must be re-pinned. No child says so.

The v1 baseline is frozen.
[ADR 0133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
ended the pre-release exception of ADR 0027 at `89151747`. This MasterPlan's
"Placement, binding and admission snapshot" integration point and plan 122 both
justify changing binding JSON and digests by ADR 0027; that justification is
gone. The affected surfaces are `durable-wire` (stable, checked by
`just keiro-gate` since `api-baseline-v1`), `cli-shikigami` (stable; the
`machines` verbs and `--explicit-base` are additive and need a golden re-pin)
and `core-exposed-modules` (provisional). Plan 122's design is already additive
(an omitted `placement` decodes to the default and is omitted on encoding; a
`HostPath` source keeps the bare-string encoding), so it probably conforms, but
it must say so under [ADR 0011](../adr/0011-defaulted-agent-fields-preserve-journal-codec-compatibility.md)
and ADR 0133, prove that a default-placement binding's digest is byte-identical
to today's, and every child must run `just api-baseline` and
`just kernel-fitness`.

One kernel is now composed two ways
([ADR 0131](../adr/0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md)).
The stock executables know no Kikan service, and `packs/kikan-shikigami` builds
its own executable for each role, including
`kikan-shikigami-workspace-supervisor`. The children add
`shikigami-machine-gateway` and `shikigami-machine` to the stock worker package
only and do not say whether the Kikan distribution composes them. The
supervisor no longer builds a Kikan-En authorizer: `Workspace.Daemon` calls
`buildConfiguredAuthority`, the kernel authority port of
[ADR 0123](../adr/0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md),
selected by trust tier
([ADR 0124](../adr/0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md)).
Every "Kikan-En" in the Decomposition Strategy and the children, including
"fresh exact Kikan-En authorization" for ADR 0036, should read "the composed
authority". No child states which trust tier may place work on a machine.

A second local workspace implementation exists.
[ADR 0125](../adr/0125-host-process-adapters-live-in-a-public-local-host-sublibrary.md)
put the local-operator adapters in `shikigami-core:local-host` (provider
`shikigami.workspace.local/1`), which the worker links. Plan 122's `LocalHost`
placement means the contained supervisor path, not that sublibrary, and
`Shikigami.Workspace.Local.Worktree` already has a `placement` field
(`SeparateWorktree | InPlace`). Plan 122's `RepositorySource` also collides with
the existing record `Shikigami.Repository.Evidence.Settings.RepositorySource`.
Rename the new types.

The field plan 122 retypes has more readers than the plan lists.
`WorkspaceRepository.source` and `WorkspaceBinding.source` are now read by
`Workspace.Catalog` (`RepositoryPolicy.source`, `repositorySource`),
`Workspace.TransferStore`, `Workspace.Host`, `Workspace.ConfiguredHost`,
`Workspace.Allocation`, and `shikigami-workers/src/Shikigami/Workers/Config.hs`,
which feeds the pinned repository evidence reader of
[ADR 0134](../adr/0134-durable-flows-read-repository-evidence-at-an-admitted-commit.md)
from the same repository list. A repository sourced `OnMachines` has no objects
on the central host, so evidence reads for it must refuse; that consumer needs
an integration point.

Two host capabilities added since the plan are outside the closed
`MachineOperation` set: coding agents as durable workers
([ADR 0126](../adr/0126-coding-agents-are-durable-workers-and-batch-qualification-is-tier-scoped.md))
and declared CLI tools and MCP servers
([ADR 0127](../adr/0127-declared-tools-carry-their-authority-and-reach-each-host-through-one-decision.md)).
An assignment placed on a machine cannot use either. Vision & Scope should
exclude them by name and selection should refuse them, as it does process tools
on an unqualified platform.

Smaller drift. The migration manifest ends at
`0055-repository-evidence-reads.sql`; plan 119's remark that MasterPlans 19 and
20 have not landed their migrations is stale (both are complete). The highest
capability handle is `CAP-38`, not `CAP-30` as plan 123 states. The dependency
graph is a frozen cohort (`docs/dependency-cohort.md`,
`nix/qualification/cohort.json`): `crypton` 1.1.5, `tls`, `crypton-connection`,
`wai-websockets`, `websockets` and `warp` are already in it, so `warp-tls` is
the only package plan 119 adds to the solve, and adding it means regenerating
the lock, which no child mentions. Mori still registers `crypton`, `warp-tls`
and `wai-websockets`; it has no project entry for `tls` or
`crypton-connection`. `nix/qualification-package.nix` still asserts seven
application packages, and packs are a sanctioned home for further Cabal
packages that did not exist when the eighth-package alternative was deferred.

### Open decisions

These are the user's to make. Each has a recommendation; none is recorded as
decided.

1. Where the machine concept lives. Either `Machine` becomes a kernel
   namespace by a new ADR, or the kernel gains only the placement port and the
   wire types the worker needs, and the registry verbs, gateway and daemon ship
   as a pack with its own executables. Recommendation: the pack. Enrollment,
   revocation and a compromised-runtime threat model are deployment concerns of
   an organization, not something a routine agent on one Mac needs, and a pack
   may own roles and executables today (`packs/kikan-shikigami-binding` does).
   Not verified: that the pack SDK can register a workspace host adapter set.
   Tables stay in `shikigami-migrations` either way, since no pack owns SQL.
2. Whether the local policy file should be a second operator grant format.
   Plan 120's JSON `LocalPolicy` and the local-operator approvals file
   (`schema/LocalOperator.dhall`, a stable baseline surface) both answer "what
   may run on my machine, for which agent and repository". Recommendation:
   settle the relationship before plan 120 fixes a format, and prefer one
   operator-authored grant vocabulary over two.
3. Whether this initiative is worth starting before a macOS process story
   exists. Native macOS containment is out of scope, so a daemon on any of the
   operator's Macs hosts edits and Git only, while the local-operator tier
   already runs approved commands there. Recommendation: keep the initiative
   deferred, as the 2026-11-12 audit advised, and when it is selected add a
   real-use gate ahead of the nine-case matrix: one real declared agent
   completing an edit and a commit on a second real machine.

### Findings on the decomposition

1. The shared protocol in Integration Points does not compile as written.
   `MachineFrame` and `MachineOutcome` both declare a constructor `Refused` in
   `Shikigami.Machine.Protocol`. Plan 119 notes this exact rule when it avoids
   the `UnqualifiedPlatform` clash and then breaks it.
2. Frame and content bounds contradict each other. Plan 119 sets `frameLimit`
   to 65536 bytes and refuses larger frames before parsing, while this
   MasterPlan, plan 119's `validReceipt`, plan 121 and plan 122 allow 1 MiB of
   read, diff and output content in a receipt, and plan 120 caps a ledger file
   at 1 MiB, which a 1 MiB payload exceeds once JSON-escaped. A legitimate
   receipt cannot cross the wire.
3. The relay check cannot pass as specified. Plan 122's `enqueueCommandTx`
   converges only for an identical envelope and refuses a different one, but
   `commandFor` builds `issuedAt` and `deadline` from the current time and the
   command id is minted in IO, so a redelivered dispatch always produces a
   different envelope. Convergence must compare the binding and operation only.
4. A lost `Command` frame is never recovered. Plan 122 marks a command
   `Delivered` when it is sent and re-delivers only `Queued` rows on a new
   session; the daemon resends only receipts it holds. A socket that dies
   between `markDeliveredTx` and the daemon's ledger write leaves the command
   `Delivered` forever. Unsettled `Delivered` commands must be re-sent on each
   new session and converge through the ledger.
5. `admitCommand` has three signatures: four arguments here, five with
   `UTCTime` in plan 120's sketch, and a sixth occupancy count in plan 120's
   prose. `PolicyRevision` is a type alias in plan 119 and a newtype in plan
   120. `onFence` takes a `FenceEnvelope` in plan 119 and a workspace and epoch
   in plan 120, and it is not stated whether the old or the new epoch is the
   one retained. The executor is `AdmittedCommand -> IO ()` in plan 120,
   returns a `ReceiptEnvelope` in plan 121, and plan 119's `onCommand` returns
   `Maybe ReceiptEnvelope` synchronously, which would hold the session for the
   length of a process launch.
6. Allowed principals are declared and never enforced. This MasterPlan says
   admission requires "the principal must be allowed"; plan 120's precedence
   list contains no principal check, `MachineRefusal` has no fitting
   constructor, and the plan's own monotonicity case asserts that the binding's
   `owner` cannot change the outcome. Acceptance 2 and 3 depend on this.
7. A partition transfer reports `FencedAndSettled` for a writer that is neither
   fenced nor settled. Plan 122 returns that outcome with a proof naming a
   pending fence. The new-workspace argument is sound, but every other reader
   of `FenceOutcome` trusts that constructor to mean what ADR 0063 says. It
   needs its own outcome, which is a change to `Shikigami.WorkerSession.Transfer`
   and belongs in Integration Points.
8. One session per machine is not stated. Nothing in plan 119 refuses a second
   concurrent session for the same machine, on the same or another gateway
   instance, and plan 122 then runs one delivery loop per session.
9. EP-3's first milestone depends on neither EP-1 nor EP-2. Extracting
   `Workspace.Physical` under six working adapters is the riskiest change to
   the single-host path, and it is held behind the whole machine line by a
   whole-child dependency. Name the dependency at milestone granularity so that
   milestone can run first or in parallel.
10. The six initiative ADRs are scheduled at the end, in plan 123, while this
    MasterPlan says "during implementation" and ADR 0129 needs its record
    before a kernel namespace is added.

### Findings on individual children

Plan 119, Milestone 3: the gateway calls `claimEnrollmentTx` on `Hello` before
the key is proven, and may reveal the distinct revocation reason from a
fingerprint lookup alone. Claim and reveal only after a valid `Proof`. The
signed message has no domain-separation label.

Plan 120, Milestone 2: a base outside `OnlyBases` is refused as
`UnknownRepository` and then listed again under `OutsidePolicy`, which is
unreachable.

Plan 121, Milestone 2: `FenceOwner` is answered from the ledger without
touching files. A fence on a connected machine with a process still running in
that workspace must settle the cgroup before it reports settlement.

Plan 122, Milestone 2: the adapter polls `inspectCommandTx` every 250
milliseconds per waiting command and the gateway pages `deliverableCommandsTx`
every 250 milliseconds per session, up to 1024 sessions. State the query load
as a bound or wake on a notification.

Plan 123: the three-guest matrix is the only definition of done. See open
decision 3.

## Surprises & Discoveries

- The kernel rebuild (MasterPlan 22) and the v1 baseline landed between this
  plan's writing and its first implementation step, and neither named this plan
  as affected. Every child cites a rule that has since changed: ADR 0027's
  exception, `domainRoots` as the only namespace gate, a single core library,
  and a Kikan-En authorizer in the supervisor. Evidence: the "What changed
  under the plan" paragraphs above, checked at `4ff64c81`.
- Operator-authored machine authority now exists twice in outline: the
  local-operator approvals file that shipped, and plan 120's local policy that
  has not. They were designed eleven days apart with no reference to each
  other.
- (EP-1) Three changes to the daemon client's interface matter to EP-2 and EP-3:
  - `MachineClient.sessions` returns `IO SessionStop` (revoked or unknown key), not `IO ()`.
  - `ClientSettings.facts` is an `IO MachineFacts` read at every `Hello`. EP-2's reload
    therefore needs only `endSession` for the next session to report the new policy revision.
  - `MachinePack.Client` exports a one-connection layer (`withGatewayConnection`,
    `authenticate`, `sendFrame`, `receiveFrame`) that EP-3's fixture driver can reuse.

  The daemon's forbidden-key refusal reads the supplied configuration sources, because the
  settei resolution report has no node for a key in an unselected branch. See plan 119's
  Decision Log and ADR 0138.

- 2026-12-01: two tooling frictions recurred across EP-1 and EP-2. FRIC-135
  (`just haskell-conventions` fails at HEAD on untouched files) was promoted to
  [IR-28](../improvement-requests/make-the-haskell-conventions-gate-pass-at-head.md); until
  it lands, each child filters the gate's findings to its changed files. FRIC-136
  (`keiro-gate` and `api-baseline` read unstaged kernel edits as stale generated code) has
  the same cause as FRIC-6 and was accepted: stage the change before either gate. EP-3 and
  EP-4 edit `shikigami-core/src`, so both rules apply to them.
- 2026-12-01 (EP-2): `run` now requires an approvals file with a `machine` section and holds an
  exclusive lock on the state directory's ledger. Any fixture that starts a daemon,
  including EP-4's and EP-5's, must write such a file and give each daemon its own state
  directory. A second `run` on one directory exits 13.
- The EP-4 M3 rehearsal of 2026-12-01 was the first run of the whole path, and every defect it found sat at a seam between plans that each child's own tests had covered. A pack site's admission could be written but not read back (plan 122 M1 against the kernel decoder). The gateway's default heartbeat equalled Warp's idle timeout, which no test used (plan 119). Diffs left out new files on both hosts (plan 121 and the central local host). Record entries lacked command ids, and the run summary knew only the central kinds (plan 122). Plan 122's Surprises & Discoveries holds the details. The real-use gate should stay ahead of the partition matrix.
- 2026-12-02 (EP-3 M2): the Linux qualification EP-3 M3, M4 and EP-5 depend on had been
  broken since 2026-11-16, when MasterPlan 22 moved the Kikan authority into
  `packs/kikan-shikigami-binding`. The frozen cohort lacked the binding, and the stock
  workspace supervisor, which no longer composes an authority, refused every launch
  (FRIC-141). It was repaired under plan 121. Separately, the translated guest intermittently
  refuses one authorization per run, because En's Biscuit restriction check runs under a 1 ms
  default limit (FRIC-143). EP-5's two-container qualification makes many more authorizations
  and needs the En fix, `mori://shinzui/en`, before its evidence can be trusted.

## Decision Log

- Decision: The daemon is a physical executor with no durable bookkeeping and no central credential; the central runtime keeps every reservation, epoch, receipt row and attempt in PostgreSQL and receives receipts through the existing independent late-receipt path.
  Rationale: IR-20 requires that a compromised runtime reach no further than each machine's grant and that the daemon hold no provider credentials. The current supervisor opens the central database, so moving it as-is would hand every machine a central credential. The physical steps are already separate modules, and `publishProcessReceipt` already settles supervisor receipts through `recordIndependentToolReceipt`, so the thin daemon reuses ADR 0060 instead of creating a second owner of epochs and receipts.
  Date: 2026-11-04

- Decision: Machine identity is a machine-held Ed25519 key authenticated per session by challenge-response over a TLS connection whose gateway certificate is pinned at enrollment; the gateway is a WebSocket endpoint served through Warp in a new `shikigami-machine-gateway` role.
  Rationale: The private key never leaves the machine, each session is bound to a fresh nonce, and revocation is a registry check at hello. Mori registers `crypton`, `warp-tls`, `wai-websockets` and `websockets` and no X.509 client-certificate helper; WebSocket through Warp shares the health, proxy and load-balancer behavior the server already has. Versions and bounds are verified against Hackage and upstream tags at implementation time.
  Date: 2026-11-04

- Decision: Local policy is the enforcement point. The effective permission is the intersection of central grant and local policy, computed by a total pure function on the machine, and every command is bound to machine, workspace, assignment, epoch, operation, attempt and claim generation.
  Rationale: The request names the machine as the enforcement point and requires a captured or forged command to fail on another machine or under another owner. A pure admission function over a validated policy file and a fence ledger is property-checkable with no runtime, and reusing `ClaimOwner` and `StateRevision "execution-attempt"` keeps ADR 0085's fences intact across the network.
  Date: 2026-11-04

- Decision: Absence is a durable queued state, a timeout is never a failure, and a transfer away from an unreachable machine starts the successor in a new workspace on an explicit approved base while the old machine receives a pending fence before any other exchange on reconnection.
  Rationale: ADR 0063 forbids a successor writing the same resource before the former writer is fenced and settled; a partition makes that proof unobtainable. A new workspace on an explicit base is a different resource, so the successor needs no fence proof from the absent machine, and the old machine's late results settle only the former attempt's accounting under ADR 0060. The request requires exactly this ("Moving one uses fenced handoff and an explicit base").
  Date: 2026-11-04

- Decision: Each platform declares its containment profile; a machine without a qualified profile hosts provisioning, edits and Git operations but refuses process operations at both the central selection and the machine's admission.
  Rationale: The request forbids silent fallback to weaker isolation and excludes native macOS containment from this delivery. Git commits use the trusted Git helper with controlled arguments against a private object store, not repository-controlled code, so they remain available without a process profile.
  Date: 2026-11-04

- Decision: Exact-artifact integration is a machine operation only when every worker workspace and the integration workspace share one machine; integrating commits that live on different machines is excluded from this delivery.
  Rationale: The outbound content contract sends commit identities and changed paths centrally, never Git objects, so neither the central host nor another machine holds the objects an integration needs. Artifact transport between machines is a separate design with its own trust questions and is recorded as future work rather than smuggled in through receipts.
  Date: 2026-11-04

- Decision: The daemon binary `shikigami-machine` lives in `shikigami-workers` for the first delivery, starts with no database, queue or Kafka configuration, and a dedicated lightweight package is a deliberate exclusion.
  Rationale: The physical workspace modules live in `shikigami-workers`, the Nix cohort asserts seven application packages, and ADR 0003 makes a package split a recorded decision rather than a drift. Splitting the physical modules out is real work with no acceptance value for IR-20; the weight cost is recorded so a later plan can take it deliberately.
  Date: 2026-11-04

- Decision: Create the intention with `mina ci --json` and associate this MasterPlan and all children with `intention_01m6m0b6zxebfv3yatcy7fvbgk`.
  Rationale: Requested by the user at creation; no recurring automation is implied.
  Date: 2026-11-04

- Decision: The 2026-11-30 refresh records its findings here and gates EP-1 on a reconciliation pass; it does not edit plans 119–123 or the Integration Points contract.
  Rationale: The first open decision moves most new modules between core and a pack, and the second may replace plan 120's policy format, so editing five children now would mean editing them twice. The contract defects (duplicate constructor, frame bound, envelope convergence, redelivery) are fixed in the same pass so the MasterPlan and plan 119 never disagree.
  Date: 2026-11-30


- Decision: The machine concept ships as the pack `packs/machine-pack` behind a kernel workspace-site port under the existing `Workspace` root. The kernel gains no namespace. (Open decision 1.)
  Rationale: The user chose this on 2026-12-01. Enrollment, revocation and a gateway are organizational deployment concerns, and ADR 0129 closed the kernel namespace list. The pack SDK had no way to contribute a workspace host, which was checked on 2026-12-01, so the port is the one kernel addition. Recorded in ADR 0135, which supersedes the 2026-11-04 decision to place the daemon in `shikigami-workers`.
  Date: 2026-12-01

- Decision: A machine's local policy is its local-operator approvals file (`schema/LocalOperator.dhall`) with an optional `machine` section. Plan 120's JSON policy format is withdrawn. (Open decision 2.)
  Rationale: The user chose this on 2026-12-01. There is one operator-authored grant vocabulary. Its agent approvals make the allowed-principal rule enforceable, which fixes finding 6. Recorded in ADR 0136.
  Date: 2026-12-01

- Decision: The initiative proceeds. A real-use gate (EP-4 M3) precedes the contained backend, the partition matrix and EP-5: one real declared agent completes an edit and a commit on a second real Mac through the daemon. (Open decision 3.)
  Rationale: The user chose this on 2026-12-01 and asked to implement. The operator's machines are Macs, and the contained file adapter is Linux-only. So the daemon's first backend is built on `shikigami-core:local-host`, which already runs on macOS, and the first use needs no Linux host.
  Date: 2026-12-01

- Decision: The children were revised against the reconciled Integration Points in one coordinated pass. EP-1 starts only after a fresh reviewer records `approved`.
  Rationale: This is the gate the 2026-11-30 review set. Revising all five children at once keeps the contract and the children from disagreeing. The first fresh review requested changes for four plan-119 contradictions and a gate that had been checked before any approval existed. Those are fixed and the set has been re-reviewed.
  Date: 2026-12-01

- Decision: `MachineRefusal` gains `PathUnavailable` (`path-unavailable`). Plan 122 maps it to the command state `refused`, as it maps every refusal. The site turns it into a tool failure naming the cause.
  Rationale: Plan 121's local-host backend found no outcome for a read of a missing file or a refused path. A read is the most common tool call, and every existing outcome either misreported it or blamed the command's shape.
  Date: 2026-12-01

- Decision: After plan 121, real use comes before plan 122 Milestone 4. The user decided this on 2026-12-02.
  - Milestone 4's worker-side placement, partition transfer, pending fences, late-receipt accounting, revocation, Nix attributes and two-container qualification are hardening. Nothing on the real-use path needs them yet.
  - The order is therefore:
    1. Relay `workspace.exec` to contained machines for local-operator runs (plan 122 Decision Log, 2026-12-02).
    2. The operator's real two-Mac gate (plan 122 Milestone 3).
    3. Milestone 4.

  Rationale: The user's standing priority is the thinnest working path before more hardening.
  Date: 2026-12-02

- Decision: EP-4's native relay cases are proved only by EP-5's three-guest matrix, and EP-4 builds no `--machine-relay` mode.
  - EP-4's mode severed the daemon's network with `container network disconnect`, a verb Apple `container` 1.5.0 does not have.
  - EP-5's `run-machines-apple.sh` severs a machine with `iptables` inside the guests. Its cases 1, 4, 5 and 7 cover every EP-4 relay case.
  - EP-4 Milestone 4 is accepted on PostgreSQL cases against the in-process fake daemon, the `aarch64-linux` packaging and ADR 0141. EP-5's start gate no longer waits for a native partition run in EP-4.
  - The central guest's worker is `kikan-shikigami-worker`, and `packages.<system>.shikigami-machine-central` builds it with the gateway and admin command.

  Rationale: One severable-machine harness instead of two, built on a mechanism that exists. See plan 122's Decision Log (2026-12-03).
  Date: 2026-12-03

- Decision: EP-5's Milestones 1 and 2 start before EP-4 is Complete. Its Milestones 3 and 4 keep the whole-child gate.
  - Milestones 1 and 2 add the inspection verbs, the daemon's `status` and `check-policy`, the pack metrics and the docs. They read only stores and records that EP-1, EP-2 and EP-4's Milestone 2 and 4 already deliver.
  - EP-4's only open item is the operator's two-Mac gate (Milestone 3). These verbs help the operator run and diagnose it.
  - The matrix (Milestones 3 and 4) still starts only once EP-4 is Complete.

  Rationale: The user ordered the work as EP-4 then EP-5, with real use first. Nothing in EP-5's first two milestones depends on the gate's outcome.
  Date: 2026-12-03

## Outcomes & Retrospective

Not Started. The 2026-11-12 audit confirms no machine-specific milestone has
landed. The existing local provider is usable without this deployment expansion;
all enrollment, policy, remote-host, relay and multi-machine acceptance remains.
The 2026-11-30 refresh found the same state and a plan set that must be
reconciled with the kernel boundary and the v1 baseline before work begins.

## Revision Notes

2026-11-12: Confirm the five unstarted children against current modules, roles,
migrations and qualification runners; assess remote deployment relevance,
separate new outcome/publication requests, and retain historical research dates.

2026-11-30: Refresh against `4ff64c81` and review the decomposition and all five
children. Add the pre-start reconciliation gate, three open decisions and the
findings, because the kernel boundary, the two compositions and the frozen
baseline changed the rules the children were written under.

2026-12-01: Apply the user's three decisions (ADRs 0135 and 0136) and rewrite Integration
Points, the Registry, the Dependency Graph and Progress. The changes fix the review's
findings: distinct `Refused` constructors, consistent frame and content bounds, convergence
on a request digest, redelivery of unsettled commands, one admission signature,
principal enforcement, `SupersededAcrossPartition`, one session per machine,
milestone-granular EP-3 and EP-4 dependencies, ADRs written by the deciding child, and
stated wake bounds. Add the real-use gate.
