---
id: 119
slug: enroll-machines-and-hold-outbound-daemon-sessions-with-revocable-identities
title: "Enroll machines and hold outbound daemon sessions with revocable identities"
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
      note: "Machine namespace is outside the closed kernel list; Refused declared twice in Protocol; 64 KiB frame limit contradicts 1 MiB content; claim and revocation reason precede proof."
  revisions:
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-02T00:04:35Z
      mode: "update"
      note: "Reconcile with ADR 0135/0136 pack and approvals decisions and fix 2026-11-30 review findings"
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-02T02:29:14Z
      mode: "implement"
      note: "Implemented Milestones 1-3: pack, registry, gateway, daemon and the two-process session check"
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-02T06:47:58Z
      mode: "implement"
      note: "Gateway idle-timeout defect from the EP-4 real-use rehearsal fixed and noted"
---

# Enroll machines and hold outbound daemon sessions with revocable identities

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Today every workspace operation Shikigami performs runs on the host that runs the central runtime. Nothing lets a second computer — a developer laptop, a build box — join a deployment, and nothing names such a computer, trusts it, or stops trusting it.

After this plan a central operator can run `shikigami-machine-admin machines offer --name laptop-a --json` (or the same verb on the Kikan distribution's `kikan-shikigami` admin command, whose pack list includes the machine pack) and receive a one-time enrollment code. The owner of the second machine runs `shikigami-machine enroll` with that code. The daemon generates an Ed25519 key pair whose private half never leaves the machine, connects outbound over TLS to a new central process, `shikigami-machine-gateway`, proves possession of the key, and prints the key's fingerprint. The central operator compares that fingerprint with the one the machine's owner reads out and runs `machines approve laptop-a --fingerprint <hex>`. From then on `shikigami-machine run` holds one authenticated, heartbeating session to the gateway and reconnects with bounded backoff whenever the network drops. `machines revoke laptop-a` is terminal: the gateway closes the live session within one heartbeat, and every later connection by that key is refused with a distinct revocation answer.

The daemon in this plan executes no workspace operation. It establishes who a machine is, proves it on every session, and fixes the one vocabulary of frames, commands, receipts, refusals and bounds that the later children of [MasterPlan 21](../masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md) agree on: local policy and admission in [plan 120](120-enforce-local-machine-policy-over-typed-bound-commands-with-a-retained-ledger.md), the machine host in [plan 121](121-host-workspace-operations-on-the-machine-with-local-deadlines-and-retained-receipts.md), the central relay in [plan 122](122-place-assignments-on-machines-and-relay-durable-commands-with-absence-and-partition-fencing.md) and operator inspection in [plan 123](123-make-machines-observable-to-operators-and-qualify-ir-20-across-severable-machines.md). This plan is EP-1 of that MasterPlan and has no prerequisite plan.

You can see it working with the MasterPlan's *session check*: `cabal test machine-distribution-test --test-options='-p "session check"'` starts the real `shikigami-machine-gateway` executable as one process against a migrated test database and the real `shikigami-machine` executable as another process. The daemon enrolls, is approved, receives a `Welcome` frame with an empty fence list, heartbeats, is revoked, has its socket closed, and is refused on reconnection, while the registry rows move through `Offered`, `AwaitingApproval`, `Enrolled` and `Revoked`. The same walk works by hand between two real Macs, which is what the MasterPlan's later real-use gate (plan 122, milestone 3) builds on.


## Progress

- [x] Milestone 1 (2026-12-01) — the pack and its vocabulary. `packs/machine-pack` exists with its main library (`MachinePack`, `MachinePack.Setting`) and its SDK-only `protocol` sublibrary (`MachinePack.Types`, `MachinePack.Bounds`, `MachinePack.Protocol`); `pack-sdk` re-exports the nine kernel modules the vocabulary names; `packs/machine-distribution` builds `shikigami-machine-admin`, and `packs/kikan-shikigami/src-shared/Packs.hs` lists `machinePack`; `shikigami-machine-admin flows` lists the `machines` pack and `--describe-config` shows `machines.gateway` and `machines.daemon`; a provisional `CliHelp` surface pins `shikigami-machine-admin`; `cabal test machine-pack-test` passes the vocabulary and protocol groups; `just haskell-conventions`, `just domain-value-types`, `just kernel-fitness`, `just api-baseline` and `just keiro-gate` pass. Done: 36 vocabulary, protocol and pack tests pass; `just domain-value-types`, `just kernel-fitness` (with the new transitive-sublibrary case), `just api-baseline` (20 surfaces clean) and `just keiro-gate` pass. `just haskell-conventions` fails only on files outside this change (FRIC-135); none of its findings is in the pack or the kernel spec. ADR 0137 is written.
- [x] Milestone 2 (2026-12-01) — the registry. The registry migration and `MachinePack.Store` exist, and the `machines offer|approve|revoke` admin verbs work against a database; the PostgreSQL groups of `machine-pack-test` prove the lifecycle, convergence, expiry, concurrency, supersession, corruption refusal and terminal revocation; the five checks pass. Done: migration `0056-machine-registry.sql` (with a `(key_fingerprint IS NULL) = (public_key IS NULL)` check and a newest-session index beside the specified one-open index), `MachinePack.Store`, `MachinePack.Admin`, and 51 passing `machine-pack-test` cases including the ten registry and five verb groups; the CLI surface pins the four `machines` subcommands.
- [x] Milestone 3 (2026-12-01) — the session check (MasterPlan gate). `MachineGatewayRole` and `MachineDaemonRole` exist; `packs/machine-distribution` also builds `shikigami-machine-gateway` and `shikigami-machine`, and a provisional `CliHelp` surface pins `shikigami-machine`; the two-process session check and its refusal cases pass in `machine-distribution-test`; `docs/operations/machines.md` documents certificates, enrollment, running and revocation; the five checks and every prior consumer's `cabal test` pass. Done: the two roles, the source-based forbidden-key refusal (17 role-requirement cases), `machine-pack:gateway` (`MachinePack.Gateway`, `warp-tls` 3.4.14), `machine-pack:daemon` (`MachinePack.Identity`, `MachinePack.Client`, `MachinePack.Daemon`), the two executables, ADR 0138 and `docs/operations/machines.md`. The three-case `machine-distribution-test` passes in about 25 seconds: configuration refusals for all three forbidden families under `--check-config` and `run` and the gateway's missing key, then the full lifecycle (enroll, approve, Welcome with no fences and the configured interval, two heartbeats, the refusal cases, `endSession` and reconnection, heartbeats past three intervals, supersession, revocation with exit 10, an immediate second refusal, an impostor answered `SessionUnknownKey`, and no secret in any captured log), then the session ceiling. `just kernel-fitness`, `just domain-value-types`, `just api-baseline` (21 surfaces clean) and `just keiro-gate` pass; `keiro-scaffold` diffs the working tree, so the gate runs with the change staged. `machine-pack-test` (51), `machine-distribution-test` (3), `shikigami-core-test` (850) and `kikan-shikigami-test` (45) pass with `TASTY_NUM_THREADS=2` and `-N2`; at default parallelism the two shared-fixture suites hit the known PostgreSQL connection and judgment-deadline friction (FRIC-51, FRIC-72, FRIC-132), and `TypeSafe judgments` fails the same two cases with and without this change when run alone at default parallelism. `just haskell-conventions` still reports only FRIC-135's files.


## Surprises & Discoveries

These were found while revising the plan on 2026-12-01 against `b3cb6342`; each changed the plan.

- `just kernel-fitness` refuses the package layout the MasterPlan names. `shikigami-core/test/Shikigami/KernelBoundarySpec.hs` (`outOfCoreViolations`) reports `PrefixedOutOfCorePackage` for any package under `packs/` whose name starts with `shikigami-`, `PackShipsExecutable` for any package that has both a library and an executable, and `PackEscapesSdk` when a pack's *main* library depends on a `shikigami-*` component other than `shikigami-core:flow-sdk` and `shikigami-core:pack-sdk`, or on `wai`/`warp` (`forbiddenInLightPackages` in `shikigami-core/test/Shikigami/PackageArchitectureSpec.hs`). Named sublibraries other than `bodies` are not checked; the Kikan binding's `intake` sublibrary uses that to link `shikigami-core`, `shikigami-workers` and Kafka. So the pack is `machine-pack`, the executables live in a separate distribution `machine-distribution`, and the gateway and daemon code live in named sublibraries (Decision Log, 2026-12-01).

  ```text
  PrefixedOutOfCorePackage: "... lives under packs/ but uses the shikigami- prefix, which names the seven stock packages."
  PackShipsExecutable:      "... is a pack with an executable; executables belong to a distribution package."
  ```

- The vocabulary cannot compile in an SDK-only library without SDK additions. `WorkspaceCoordinate`, `CapturedBytes` and `OutputTruncation` (`Shikigami.Workspace.Value`), `WorkspaceRef`, `TransferIntent` and `FenceOutcome` (`Shikigami.WorkerSession.Transfer`), `Replacement` and `FileReceipt` (`Shikigami.Workspace.Provider`), `ProcessView` (`Shikigami.Workspace.Protocol`), `GitCommitRequest` and `GitCandidate` (`Shikigami.Workspace.GitTypes`), `ClaimOwner` (`Shikigami.Execution.Claim`) and `AssignmentKey` (`Shikigami.Execution.AssignmentKey`) are in neither `flow-sdk` nor `pack-sdk` (`kernel.sdkModules` in `tools/style/module-ownership.json`). The revised contract assigns these seven re-exports to EP-1. The contract's later operation and outcome shapes add two more that it does not list: `LaunchProcess !RuleName` names `Shikigami.Trust.LocalOperator.Approvals.RuleName`, and `Provisioned` carries `Shikigami.Workspace.Instructions.InstructionBundle`. Under the contract's own rule (a needed kernel type is a reviewed pack-SDK addition listed by the child that first needs it), this plan adds both, nine in all.
- A pack setting is never required (`whenAbsent` in `shikigami-core/src/Shikigami/Pack/Setting.hs`), so "the gateway requires its pack settings" needs the kernel's `roleRequiredKeys` to name the pack key and `missingRequirements` to look it up in `AppConfig.packSettings`.
- There is no queue setting: the run queue lives in PostgreSQL and is reached only through `database.connection_string` (environment `PG_CONNECTION_STRING`). The development shell's hook in `nix/haskell.nix` exports `PG_CONNECTION_STRING`, so a daemon started inside `nix develop` is refused by design unless the variable is unset.
- Packs are outside the Nix cohort. `tools/qualification/export-cohort.py` (`closure`) exports only the closure of the seven `shikigami-*` packages, so neither the pack nor a dependency used only by the pack enters `nix/qualification/cohort.json`. `warp-tls` is not in the current solve and depends on `tls-session-manager`, which is not in it either.
- Developers usually export provider keys. `kernelEnvironmentBindings` in `shikigami-core/src/Shikigami/App/Config.hs` maps eleven environment variables to keys the daemon must refuse: `PG_CONNECTION_STRING`; `SHIKIGAMI_KAFKA_BROKER`, `SHIKIGAMI_KAFKA_ACTIVITY_TOPIC`, `SHIKIGAMI_KAFKA_EVENTS_TOPIC`, `SHIKIGAMI_KAFKA_STREAM_GROUP`, `SHIKIGAMI_KAFKA_EVENTS_GROUP`, `SHIKIGAMI_KAFKA_INCLUDE_AGENT_ACTORS` and `SHIKIGAMI_KAFKA_DEAD_LETTER_QUEUE`; and `ANTHROPIC_API_KEY`, `OPENAI_API_KEY` and `TYPESAFE_API_KEY` (to `credentials.providers.anthropic.api_key`, `credentials.providers.openai.api_key` and `credentials.providers.typesafe.api_key`). A daemon started from an ordinary developer shell is therefore refused unless all of them are unset, so the session check, the walk-through and `docs/operations/machines.md` unset every one, and the kernel exports the list rather than each caller copying it.
- `just haskell-conventions` scans only paths that start with `shikigami-` (`tools/style/check_haskell.py`, `check_repository`), so it checks this plan's kernel edits but not the pack, and the pack needs no `domainRoots` entry.

- (Milestone 3) The settei resolution report omits keys in unselected configuration branches. Under the daemon role, `ANTHROPIC_API_KEY` set in the environment resolved as `credentials.providers.anthropic.api_key = <not selected>` (`--explain-config`), so a check over `reportOf result` saw no supplied key. The refusal reads the sources instead (Decision Log).
- (Milestone 3) `tls` 2.4.4 accepts `Network.Socket.Socket` as a backend directly (`HasBackend Socket`), and `websockets` 0.13.0.0 bounds both a frame and a whole message (`connectionFramePayloadSizeLimit`, `connectionMessageDataSizeLimit`), so both are set to `frameBytes` on the gateway and the client.
- Found by plan 122's real-use rehearsal (2026-12-01): with the default 30-second heartbeat, every session ended after 30 to 60 seconds, because Warp closes a connection that it has seen no traffic on for its idle timeout. The session check used a 5-second heartbeat, whose replies kept the connection alive. The gateway now pauses Warp's timeout once a session is authenticated; two unanswered heartbeats still end it. A `machine-distribution-test` case with a 70-second heartbeat fails at 30 seconds without the fix. The daemon now also logs `machine.daemon.session.ended` with the reason a session ended.

## Decision Log

- Decision: The daemon is a physical executor with no central credential. It never receives a database connection string, an authority client (the central runtime keeps the composed authority of ADR 0123 and ADR 0124), a model provider credential or a Kafka setting, and `MachineDaemonRole` refuses to start when `database.connection_string`, any `kafka.*` key or any `credentials.providers.*` key is supplied; `--check-config` reports the same refusal.
  Rationale: IR-20 requires that a compromised central runtime reach no further than a machine's local grant and that the daemon hold no provider credentials. The existing supervisor opens the central database; copying it to a remote machine would hand every machine a central credential.
  Date: 2026-11-04

- Decision: Machines authenticate per session by Ed25519 challenge-response over a TLS connection whose gateway certificate is pinned at enrollment, not by mutual TLS with client certificates.
  Rationale: The private key never leaves the machine, each session is bound to a fresh 32-byte server nonce so a captured proof cannot be replayed, and revocation is a registry check after the proof. Mori registers `crypton` for Ed25519 and SHA-256 but no X.509 client-certificate helper, so challenge-response avoids a certificate authority and client-certificate plumbing.
  Date: 2026-11-04

- Decision: The gateway is a WebSocket endpoint served through Warp with `warp-tls` and `wai-websockets`, one WebSocket message per JSON frame.
  Rationale: `warp`, `websockets` and `wai-websockets` are already in the solve, and a raw framed TCP stream would need its own length-prefix protocol and TLS plumbing for no gain.
  Date: 2026-11-04

- Decision: The daemon binary `shikigami-machine` lives in `shikigami-workers` for the first delivery. Superseded on 2026-12-01 by [ADR 0135](../adr/0135-machine-daemons-ship-as-a-pack-behind-a-kernel-workspace-site-port.md): both executables ship from a distribution that composes the machine pack.
  Rationale: (historical) The physical workspace modules live in `shikigami-workers`, and ADR 0003 makes a package split a recorded decision.
  Date: 2026-11-04

- Decision: Revise this plan against the reconciled MasterPlan contract of 2026-12-01, ADR 0135 (the machine concept is a pack behind a kernel workspace-site port), ADR 0136 (the machine's local policy is the local-operator approvals file) and the 2026-11-30 review findings. Everything that knows what a machine is moves out of `shikigami-core`, `shikigami-workers` and `shikigami-server` into the pack; the kernel gains only two `Role` constructors, a required-pack-key rule and a forbidden-key rule in `Shikigami.App.Config`, and nine pack-SDK re-exports. The protocol now has distinct `SessionRefused` and `RefusedByMachine` constructors, four bounds in `MachinePack.Bounds`, a domain-separated signed message, no registry change or specific refusal before a valid proof, one open session per machine, a non-blocking session handler with a receipt queue, `PrincipalNotApproved` and `DeadlinePassed` refusals, a `PolicyRevision` newtype and the `NoProcessProfile` containment constructor. This plan writes two initiative ADRs during implementation.
  Rationale: The user's 2026-12-01 decisions and the review's findings; the contract in the MasterPlan's Integration Points wins where it and this plan disagreed.
  Date: 2026-12-01

- Decision: The pack is the Cabal package `machine-pack` in `packs/machine-pack` (module root `MachinePack`), not `shikigami-machines`. Its main library (`MachinePack`, exporting `machinePack :: FlowPack`, with `MachinePack.Setting`, `MachinePack.Store` and `MachinePack.Admin`) depends only on the two SDK components, non-forbidden Hackage packages and the pack's own `protocol` sublibrary. The SDK-only sublibrary `machine-pack:protocol` holds `MachinePack.Types`, `MachinePack.Protocol` and `MachinePack.Bounds`. The sublibrary `machine-pack:gateway` holds `MachinePack.Gateway` (and plan 122's `MachinePack.Relay`) and may depend on `shikigami-core`, `shikigami-migrations`, `shikigami-workers`, `warp`, `warp-tls` and `wai-websockets`. The sublibrary `machine-pack:daemon` holds `MachinePack.Identity`, `MachinePack.Client` and `MachinePack.Daemon` (and later plans' `Policy`, `Ledger` and `Host`) and depends on `shikigami-core` but not on `shikigami-workers`. The main library never depends on `gateway` or `daemon`. The executables are in the library-less distribution `machine-distribution` in `packs/machine-distribution`: `shikigami-machine-admin` (`app/admin/Main.hs`, the admin command composed with `[machinePack]`, Milestone 1), `shikigami-machine-gateway` (`app/gateway/Main.hs`) and `shikigami-machine` (`app/machine/Main.hs`) (Milestone 3); plan 122 adds `shikigami-machine-agent-run` and `shikigami-machine-worker`. `packs/kikan-shikigami/src-shared/Packs.hs` lists `machinePack`; `packs/examples-distribution` is not changed.
  Rationale: `just kernel-fitness` refuses a `shikigami-` prefixed pack and a pack with executables, and refuses `wai`/`warp` or a non-SDK core component in a pack's main library (Surprises & Discoveries). The Kikan binding's `intake` sublibrary is the existing precedent for role code in a named sublibrary. Splitting gateway and daemon keeps the laptop daemon from linking the worker package. The name follows `flow-pack-*` ↔ `FlowPack.*`. The MasterPlan contract states this layout.
  Date: 2026-12-01

- Decision: Milestone 1 adds `Shikigami.Workspace.Value`, `Shikigami.WorkerSession.Transfer`, `Shikigami.Workspace.Provider`, `Shikigami.Workspace.Protocol`, `Shikigami.Workspace.GitTypes`, `Shikigami.Execution.Claim` and `Shikigami.Execution.AssignmentKey` (the contract's seven), plus `Shikigami.Workspace.Instructions` and `Shikigami.Trust.LocalOperator.Approvals`, to the `reexported-modules` of `shikigami-core:pack-sdk` and to `kernel.sdkModules.pack-sdk` in `tools/style/module-ownership.json`. The `Shikigami.Pack.Sdk` facade and its golden export list do not change. EP-4's additions (the site registration, the receipt stores, `recordIndependentToolReceipt`) come later on top.
  Rationale: The contract places `Types` and `Protocol` in the SDK-only `protocol` sublibrary that the main library depends on, so every kernel type they name must come through an SDK. The last two are needed by the contract's `LaunchProcess !RuleName` and `Provisioned` instruction bundle; the contract's rule makes them EP-1's additions although its list names seven. The modules are already in the core's main library (`core-exposed-modules` is unchanged) and their opaque values keep private constructors (ADR 0080).
  Date: 2026-12-01

- Decision: `Hello` carries the machine's public key in both forms (returning and enrolling). The gateway verifies the `Proof` against the presented key before reading anything from the registry, then requires the stored fingerprint for that machine id to equal the presented key's fingerprint before it reveals a status. When enrolling, the signed message names the offer id where a returning machine names its machine id.
  Rationale: The contract requires that the gateway read and change registry state only after a valid proof; a returning `Hello` without the key would force a registry read to verify. Requiring the stored key to match before revealing `Revoked` or `AwaitingApproval` means a proof made with a freshly generated key learns nothing about another machine.
  Date: 2026-12-01

- Decision: The bounded content of one receipt (read bytes, diff bytes, and the stdout and stderr prefixes plan 121 puts in `ProcessOutput`) totals at most `contentBytes` (1 MiB) of raw bytes, base64-encoded, as `Shikigami.Workspace.Protocol.validView` already caps stdout plus stderr. A `ReplaceFile` command's content is at most `contentBytes` of UTF-8, and a sender refuses to encode any frame above its bound. This plan declares `LaunchInput` (`seconds`, `outputBytes`, private constructor, `mkLaunchInput`) and `ProcessOutput` (`stdout` and `stderr` as `OutputPrefix {bytes :: BoundedContent, truncation}`) in `MachinePack.Protocol` exactly as plan 121 specifies them, with strict codecs; plan 121 owns their meaning, the bounding helpers (`noOutput`, `boundedOutput`) and admission's ceiling comparison.
  Rationale: With at most 1 MiB of content per receipt, base64 (4/3) plus the envelope stays under the 2 MiB authenticated frame bound; the contract now states the per-receipt total. The constructors that carry `LaunchInput` and `ProcessOutput` belong to this plan's closed sums, and the contract forbids shipping placeholder shapes on the wire, so the final shapes are declared here even though nothing sends a process command or receives a process outcome before plan 121.
  Date: 2026-12-01

- Decision: Align with the contract as revised after this plan's first 2026-12-01 pass: the `protocol` sublibrary and `machine-distribution` with `shikigami-machine-admin`, `machinePack` only in the Kikan pack list, `MachinePack.Identity` as this plan's (key, machine id, gateway pin) while plan 120's ledger keeps fences, provisioned commits and commands, `CommandBinding.base :: Maybe` with `origin :: CommandOrigin`, `Provision !BaseSelector`, `LaunchProcess !RuleName !LaunchInput`, `Integrate !(NonEmpty WorkspaceRef)`, `ProcessObserved !ProcessView !ProcessOutput`, `Provisioned` carrying the resolved commit and instruction bundle, `onSessionOpened` in `MachineSessionHandler`, a forbidden-key rule covering `database.connection_string`, `kafka.*` and `credentials.providers.*`, and provisional `CliHelp` surfaces for `shikigami-machine-admin` and `shikigami-machine`.
  Rationale: The MasterPlan's Integration Points are the contract and win where this plan differed.
  Date: 2026-12-01

- Decision: The opaque-value compiler probes for the pack go in a new `tests/types/machine-values.py`, run by `just domain-value-types`, following `tests/types/watchdog-values.py`.
  Rationale: A probe must compile a module against the built component and expect GHC to refuse it; that harness exists only as these scripts. Writing a Haskell harness is outside this plan; the script is glue around GHC.
  Date: 2026-12-01


- Decision: Constructors whose record fields the plan sketched as partial (`ConnectionState`, `HelloFrame`, `CommandOrigin`, `MachineOperation`'s `ReadFile`/`ListFiles`/`GitDiff`/`AdmitWrite`, and `MachineOutcome`'s `Provisioned`/`FileRead`/`FilesListed`/`GitObserved`/`Integrated`) are positional, with their meaning in Haddock comments. The JSON keys stay the named ones (`since`, `session`, `operationId`, `path`, `limit`, `commit`, …).
  Rationale: The pack builds with `-Wpartial-fields`, and a record field present in only some constructors of a sum is a partial selector in all but name. Positional fields keep every pattern total; the wire vocabulary is unchanged. `originOperation` is the one accessor a consumer needs across constructors.
  Date: 2026-12-01

- Decision: `MachinePack.Types` also exports `machinePublicKeyFrom` (the public half of a generated secret key), `machinePublicKeyEd25519` (the key for verification), `certificateFingerprintBytes` (the 32 bytes the signed message embeds), `parseEnrollmentCodeDigest`/`enrollmentCodeDigestText` (the registry column), `policyRevisionCoordinate`, and the three codec helpers `exactKeys`, `hexText` and `parseHex` that `MachinePack.Protocol` shares. `MachinePack.Protocol` adds `machineSignature`/`verifyMachineSignature`, `sessionNonceFrom`/`sessionNonceBytes`, `frameTag` (the log-safe tag), `originOperation`, `outcomeContentBytes`, `boundedContentBytes`, `launchSeconds`/`launchOutputBytes` and `heartbeatSecondsNumber`.
  Rationale: Each is the minimal observer or checked constructor a later milestone or child needs; none exposes a constructor, so every opaque value stays unforgeable (`tests/types/machine-values.py`).
  Date: 2026-12-01

- Decision: The kernel-fitness extension computes the sublibraries a pack's main library reaches through `<package>:<sublibrary>` dependencies, transitively, and holds each to the main library's rule (`SdkSublibraryEscapesSdk pack sublibrary dependency`). The test-suite in Milestone 1 does not yet depend on `shikigami-migrations:test-support`; Milestone 2 adds it with the PostgreSQL groups.
  Rationale: As specified; the test-support dependency is unused until the registry exists.
  Date: 2026-12-01

- Decision: The store passes one JSON argument to every statement and reads rows as `jsonb_build_object` projections decoded in Haskell, as the watchdog store does. A refused claim condemns its transaction like every other refusal. A repeated claim with the same code and key returns the existing record even after the offer has expired, and is checked before expiry; a revoked machine's offer refuses a claim with `MachineIsRevoked`. `offerEnrollmentTx` refuses an expiry at or before `now` with `OfferExpired`. `recordSessionClosedTx` on an unknown session changes nothing; `sessionIsOpenTx` on an unknown session is `MachineCorrupt`, because the gateway only asks about sessions it opened.
  Rationale: The daemon that crashed after its proof must be able to rerun `enroll` without a new offer; the row lock makes the replay check race-free. The JSON-argument style keeps each statement's binding readable and matches the existing pack store.
  Date: 2026-12-01

- Decision: The daemon's forbidden-key refusal reads the supplied sources (the configuration files, the environment, the named flags and `--set`), through `sourceLeaves`, not the resolution report. Built-in and derived sources are skipped, so a default never counts as supplied, and an environment-supplied key is reported with its variable through `kernelEnvironmentName`.
  Rationale: The report has no resolved node for a key in an unselected configuration branch. The provider credential keys sit in such branches, so `ANTHROPIC_API_KEY` resolved as `<not selected>` and the report-based check let it through (Surprises & Discoveries). Reading the sources refuses the key wherever it was supplied, which is what ADR 0138 requires.
  Date: 2026-12-01

- Decision: `MachineClient.sessions` returns `IO SessionStop` (`StoppedRevoked` or `StoppedUnknownKey`) instead of `IO ()`, and an interruption propagates as an exception. `MachineClient` exports only `sendReceipt` and `sessions`; `newMachineClient :: ClientSettings -> (MachineClient -> MachineSessionHandler) -> IO MachineClient` ties the handler to the client it answers through. `MachinePack.Client` also exports the one-connection layer (`GatewayTarget`, `withGatewayConnection`, `sendFrame`, `receiveFrame`, `authenticate`, `enrollMachine`), which `enroll` and the session check's raw frame client use. The client ends a session after three heartbeat intervals with no frame. `ClientSettings.facts` is an `IO MachineFacts` read at every `Hello`, so plan 120's reload reaches the next session through `endSession` without rebuilding the client.
  Rationale: `run` must exit 10 or 11 by the gateway's answer; a typed result says which without an exception type for an expected outcome. The one-connection layer keeps the TLS pin and the handshake in one place for the daemon, the tests and plan 121. The silence limit stops a daemon waiting forever on a gateway that vanished without closing the connection.
  Date: 2026-12-01

- Decision: `shikigami-machine`'s subcommand is optional, so `shikigami-machine --check-config` works by itself; without a diagnostic flag and without a command it exits 2. A configuration or identity refusal (missing `machines.daemon`, an unsafe or incomplete state directory, a changed gateway pin) exits 4, beside the specified 10, 11 and 12.
  Rationale: `--check-config` should not need a verb, as the admin command's does not. Exit 4 is already the configuration refusal status.
  Date: 2026-12-01

- Decision: `warp-tls` 3.4.14 and `tls-session-manager` 0.1.1 are pinned in `cabal.project`. The gateway's TLS certificate for the session check is a committed test-only fixture made with the operations guide's `openssl` command, not one generated per run.
  Rationale: `cabal build all --dry-run` selected these versions and moved nothing else. `warp-tls` 3.4.15 and later need `network` 3.2.10 or later, and the solve freezes `network` 3.2.9.0. A fixture exercises the exact command the operator runs and avoids writing P-256 signing code in the test.
  Date: 2026-12-01

- Decision: The operations guide is linked from `docs/README.md`, because `docs/operations/README.md` does not exist. ADR 0138 is not added to `docs/adr/README.md`, which describes the corpus and lists no records.
  Rationale: The plan named two indexes that do not exist in that form; the docs index is where operations guides are linked.
  Date: 2026-12-01

## Outcomes & Retrospective

Completed 2026-12-01 in three commits (`726fca58`, `cc5e83d5`, `cd8aa59d`). A machine can now be offered, enrolled from its own process, approved, connected, superseded and revoked, against a real gateway over TLS. The two-process session check proves each step and each refusal. The daemon refuses every central credential before it starts, and no log carries a secret. Later children inherit:

- the vocabulary and wire protocol (`machine-pack:protocol`);
- the registry store;
- `GatewayHooks`, which plan 122 fills;
- `MachineSessionHandler`, `MachineClient` and `endSession`, which plans 120 and 121 consume. `ClientSettings.facts` is read at every `Hello`, so plan 120's reload needs no client rebuild.

What differed from the plan:

- The forbidden-key refusal reads the supplied configuration sources rather than the resolution report, which omits keys in unselected branches.
- `sessions` returns a typed `SessionStop`.
- The client exports a one-connection layer that the tests and `enroll` share.
- The daemon's subcommand is optional, so `--check-config` stands alone.

All of these are in the Decision Log. ADRs 0137 (session identity) and 0138 (no central credential) record the durable decisions.

Lessons:

- A two-process check is worth its 25 seconds. It is the only test that runs the TLS pin, the PEM key loading and the real exit statuses.
- The heartbeat and revocation timings follow from the 5-second floor of `heartbeatSecondsRange`.

Friction:

- FRIC-135 (`just haskell-conventions` fails at HEAD on files outside the change) stays `logged`. Its findings belong to the owners of `RemoteMcpWorkflowSpec`, `Repository.Evidence` and the generated WorkerSession modules.
- FRIC-136 (`keiro-gate` fails on any unstaged kernel edit) stays `logged`. Narrowing `keiro-scaffold`'s `git diff` to the generated paths would remove it.
- At default parallelism the shared PostgreSQL fixture and the 100 ms judgment deadline failed again. This is a recurrence of the accepted FRIC-51, FRIC-72 and FRIC-132, and the documented `TASTY_NUM_THREADS=2` workaround passed every suite.


## Context and Orientation

Shikigami is a Cabal multi-project Haskell service. Seven *stock packages* hold the kernel and the stock executables: `shikigami-core` (domain behavior and PostgreSQL stores), `shikigami-workers` (long-running processes), `shikigami-server` (the HTTP server and the stock `shikigami` admin command), `shikigami-agent` (`shikigami-agent-run`), `shikigami-migrations` (the ordered SQL migrations and the `test-support` sublibrary that gives a test an isolated migrated database), `shikigami-api` and `shikigami-client`. `shikigami-core` compiles its modules in a private `library internal` and re-exports a pinned set from its main library and from public sublibraries; `docs/architecture/packages.md` describes the arrows.

[ADR 0129](../adr/0129-the-kernel-owns-primitives-and-use-cases-ship-as-declarations-or-packs.md) closed the list of kernel namespaces (the `kernel` section of `tools/style/module-ownership.json`); a use case that needs Haskell ships as a *flow pack* under `packs/`. A *pack* is a package with a main library, optional sublibraries and a test suite and no executable; its main library may depend on `shikigami-core:flow-sdk` and `shikigami-core:pack-sdk` only, among Shikigami components. A *distribution* is a package with executables and no library; each `main` passes a list of packs to a role's entry point. `just kernel-fitness` (`cabal test shikigami-core-test --test-options='-p "kernel boundary"'`, implemented in `shikigami-core/test/Shikigami/KernelBoundarySpec.hs`) enforces all of this and pins each SDK component's `reexported-modules` against `kernel.sdkModules`. [ADR 0131](../adr/0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md) composes the kernel two ways: the stock executables know no pack, and `packs/kikan-shikigami` is the organizational distribution, whose executables all use one pack list in `packs/kikan-shikigami/src-shared/Packs.hs`. `packs/examples-distribution` is the small non-Kikan distribution (`app/admin/Main.hs` is `runAdminWith [examplesPack]`); this plan models `packs/machine-distribution` on it and does not change it. The precedent for a pack that owns roles is the Kikan binding: `packs/kikan-shikigami-binding` keeps its main library on the SDK and puts the Kafka consumers in the named sublibrary `intake`, whose `Kikan.Shikigami.Binding.Intake.Role` builds `consumeStreamRoleInfo` for the distribution's executable `kikan-shikigami-consume-stream`.

[ADR 0135](../adr/0135-machine-daemons-ship-as-a-pack-behind-a-kernel-workspace-site-port.md) puts the machine concept in a pack and gives the kernel one port, the *workspace site*, which plan 122 adds. [ADR 0136](../adr/0136-a-machine-local-policy-is-the-local-operator-approvals-file.md) makes a machine's local policy its local-operator approvals file (`schema/LocalOperator.dhall`), which plan 120 extends. This plan touches neither the site port nor the approvals schema.

Terms. A *machine* is a computer an operator enrolls so the central runtime can later run workspace operations on it. The *daemon* is the long-running process on that machine, `shikigami-machine`. The *gateway* is the central process, `shikigami-machine-gateway`, that accepts the daemon's outbound connection. An *enrollment offer* is a central row holding the SHA-256 digest of a one-time code and an expiry. *Claiming* an offer is what the daemon does on its first connection with the code and its public key. *Approving* is the central operator confirming the key fingerprint. *Revoking* is the terminal status that refuses every later session. A *session* is one authenticated connection with its own allocated id. A *frame* is one JSON object sent as one WebSocket message. A *fence* is a per-workspace mark that refuses commands from an older owner epoch; this plan carries fences in the protocol and applies none (plans 120 and 121 do). A *bound* is a numeric limit checked before work: here, frame sizes, content sizes and timeouts.

Existing shapes this plan follows. `shikigami-core/src/Shikigami/Workspace/Protocol.hs` is the stock supervisor's wire contract: a `keys` helper that refuses an object with unexpected keys, `Show` instances that render `<protected>`, and `validView`, which caps stdout plus stderr at 1048576 bytes. `shikigami-core/src/Shikigami/Workspace/RpcClient.hs` bounds request frames at 4096 bytes and replies at 8192 bytes and validates every reply against its request. `shikigami-core/src/Shikigami/Workspace/Types.hs` shows an allocated identity: `WorkspaceId` over `KindID "shikigami_workspace"` from `Data.KindID.V7` (package `mmzk-typeid`), with `parseWorkspaceId` (refusing a foreign prefix, a non-UUIDv7 payload and a noncanonical encoding), `workspaceIdFromUUID`, `workspaceIdText` and `newWorkspaceId`. `shikigami-core/src/Shikigami/Workspace/Value.hs` shows checked scalars with private constructors (`RpcRequestSeconds`, `RpcPeerUserId`, `CapturedBytes`) and the scoped text `WorkspaceCoordinate (scope :: Symbol)` with `workspaceCoordinate` and `workspaceCoordinateText`. `shikigami-core/src/Shikigami/App/Config.hs` owns the closed `Role` sum (`ServerRole … StreamConsumerRole | EventConsumerRole … MigrateRole`, deriving `Bounded` and `Enum`) with `roleBinary`, `defaultHealthPort` (8091–8094 are taken), `roleRequiredKeys` and `missingRequirements`; `shikigami-core/src/Shikigami/App/Config/Load.hs` (`appConfigRunWith`) resolves configuration, rejects unknown keys and exits 4 on a missing required key, including under `--check-config`. `shikigami-core/src/Shikigami/App/Role.hs` defines `RoleInfo {binaryName, role, packSettings, parserInfo}` and `runRole`. A pack declares settings as `Shikigami.Pack.Setting.PackSetting {key, environment, description, expectation, shape, whenAbsent, validate}` (`packs/flow-pack-watchdog/src/FlowPack/Watchdog/Setting.hs` is a small example with `shape = JsonSetting`) and operator verbs as `Shikigami.Pack.Admin.AdminVerb {name, parser}`, where the parser yields an `AdminContext -> IO ()` and `AdminContext.runStore` opens the verified store; `shikigami-server/src/Shikigami/Server/Command.hs` (`runAdminWith`) mounts every composed pack's verbs. `packs/flow-pack-watchdog` shows a pack whose main library runs its own hasql statements (`FlowPack.Watchdog.Store`) against tables that live in `shikigami-migrations`. `shikigami-workers/src/Shikigami/Health/Worker.hs` (`serveProbesWith`) serves the two probe routes a worker role answers.

Values follow [ADR 0080](../adr/0080-opaque-checked-values-do-not-expose-generic-construction.md) (private constructors, checked parsers, no `Generic`, no `IsString`), [ADR 0081](../adr/0081-validated-results-use-private-seals-and-public-read-views.md) (sealed validated results with read views), [ADR 0094](../adr/0094-accounting-entities-use-allocated-identities-and-root-origin-receipts.md) (allocated identities are private `KindID` UUIDv7 values with singular prefixes), [ADR 0101](../adr/0101-process-intent-decoding-preserves-launch-and-receipt-uncertainty.md) (a store read decodes inside the transaction and refuses a corrupt row instead of treating it as absent), and [the record patterns](mori://shinzui/haskell-jitsurei/docs/core-record-patterns): unprefixed strict fields under `DuplicateRecordFields` and `NoFieldSelectors`, `OverloadedRecordDot` reads, explicit deriving strategies. The cross-repository standards are [the domain scalar standard](mori://shinzui/keiro-runtime-patterns/docs/architecture-domain-newtypes-and-typeids) and [the Settei service standard](mori://shinzui/keiro-runtime-patterns/docs/config-settei-service-standard).

Other decisions that bind this plan: [ADR 0020](../adr/0020-readiness-covers-only-what-restarting-can-fix.md) (readiness covers only what a restart can fix; the gateway's readiness is its database); [ADR 0021](../adr/0021-operator-verbs-wrap-the-owning-library.md) (an operator verb wraps the owning library; the verbs call `MachinePack.Store`); [ADR 0026](../adr/0026-outbound-sink-credentials-stay-opaque-and-http-policy-lives-at-the-process-boundary.md) (credentials stay opaque and transport policy lives at the process boundary, which is how the TLS material and the private key are handled); [ADR 0047](../adr/0047-public-api-authentication-is-a-verifier-at-the-vertical-mount.md) (one indistinguishable refusal for every bad credential); [ADR 0133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md) (every public surface has a pinned baseline, `just api-baseline` checks it, and a change obeys the surface's stability level). This plan changes no workflow body, so [docs/workflow-versioning.md](../workflow-versioning.md) applies only as a check: `just keiro-gate` must pass unchanged.

Dependencies. The solve at `index-state: 2026-12-01T09:29:02Z` already contains `crypton` 1.1.5, `crypton-x509` 1.9.1, `tls` 2.4.4, `network` 3.2.9.0, `warp` 3.4.16, `wai` 3.2.5, `wai-websockets` 3.0.1.2 and `websockets` 0.13.0.0 (read from `dist-newstyle/cache/plan.json`). `warp-tls` is new: the local Mori corpus (`mori registry show yesodweb/wai --full`, source under the `wai/warp-tls` subdirectory) has 3.4.14.1, which needs `tls >= 2.1.3 && < 2.5`, `warp >= 3.3.29 && < 3.6` and `tls-session-manager`, also new. Ed25519 is `Crypto.PubKey.Ed25519` in `crypton` (`generateSecretKey`, `toPublic`, `sign`, `verify`, `publicKey`, `signature`). Verify each released version on Hackage and the upstream tag before writing a bound; the local corpus may lag (its `crypton` checkout is 2.1.3 while the solve uses 1.1.5).


## Plan of Work

### Milestone 1: The pack and its vocabulary

At the end of this milestone the pack exists, compiles against the SDK, defines every type the later children consume, and is composed by the new admin executable `shikigami-machine-admin` and by the Kikan distribution, so `cabal run shikigami-machine-admin -- flows` lists `machines` under `packs:` and `cabal run shikigami-machine-admin -- --describe-config` shows the two machine settings. Nothing connects to anything yet.

Create `packs/machine-pack/machine-pack.cabal` modeled on `packs/flow-pack-watchdog/flow-pack-watchdog.cabal` (same `common` stanza and extensions, `-Werror=missing-fields`). Its `library protocol` stanza (`visibility: public`, `hs-source-dirs: protocol`) exposes `MachinePack.Types`, `MachinePack.Bounds` and `MachinePack.Protocol` and depends on `aeson`, `base`, `base64-bytestring` (in the solve), `bytestring`, `containers`, `crypton`, `mmzk-typeid`, `shikigami-core:flow-sdk`, `shikigami-core:pack-sdk`, `text`, `time` and `uuid`, and on no other Shikigami component. The main library (`hs-source-dirs: src`) exposes `MachinePack` and `MachinePack.Setting` in this milestone (`MachinePack.Store` and `MachinePack.Admin` join in Milestone 2) and depends on `machine-pack:protocol`, the two SDK components and Hackage packages only; it never depends on the `gateway` or `daemon` sublibraries added in Milestone 3. Add `test-suite machine-pack-test` (`hs-source-dirs: test`, `test/Main.hs`) depending on `machine-pack`, `shikigami-core`, `shikigami-migrations:test-support`, `tasty` and `tasty-hunit`. 

Before the pack compiles, extend `shikigami-core:pack-sdk`. In `shikigami-core/shikigami-core.cabal`, `library pack-sdk`, add these nine modules to `reexported-modules`, keeping the list sorted: the contract's seven, `Shikigami.Execution.AssignmentKey`, `Shikigami.Execution.Claim`, `Shikigami.WorkerSession.Transfer`, `Shikigami.Workspace.GitTypes`, `Shikigami.Workspace.Protocol`, `Shikigami.Workspace.Provider` and `Shikigami.Workspace.Value`, and the two the contract's operation shapes require, `Shikigami.Trust.LocalOperator.Approvals` (`RuleName`) and `Shikigami.Workspace.Instructions` (`InstructionBundle`). Add the same nine names to `kernel.sdkModules.pack-sdk` in `tools/style/module-ownership.json`. The remaining vocabulary the pack names is already in `flow-sdk`: `Shikigami.Agent.Name` (`AgentName`), `Shikigami.Agent.Principal` (`AgentIdentity`), `Shikigami.Execution.Identity` (`OperationId`, `AttemptId`), `Shikigami.Repository` (`RepositoryId`), `Shikigami.StateRevision` (`StateRevision`), `Shikigami.Workspace.Process` (`ProcessReceipt`) and `Shikigami.WorkerSession.Types` (`WorkerSessionId`). The `Shikigami.Pack.Sdk` facade and `shikigami-core/test/golden/sdk/Shikigami.Pack.Sdk.txt` do not change; every added module is already re-exported by the core's main library, so the `core-exposed-modules` surface does not change either.

Create `packs/machine-pack/protocol/MachinePack/Types.hs`. It owns the shared vocabulary and imports nothing from the later children. The four allocated identities follow `WorkspaceId` exactly, each with a parser that refuses another prefix, a non-UUIDv7 payload and a noncanonical encoding, a from-UUID capture, a text renderer, a UUIDv7 minter used only by the owning store or ledger, and JSON over the canonical text. No identity has `Generic`, `IsString` or a coercion escape.

```haskell
newtype MachineId = MachineId (KindID.KindID "shikigami_machine")                      deriving stock (Eq, Ord, Show)
newtype EnrollmentOfferId = EnrollmentOfferId (KindID.KindID "shikigami_machine_enrollment") deriving stock (Eq, Ord, Show)
newtype MachineSessionId = MachineSessionId (KindID.KindID "shikigami_machine_session")  deriving stock (Eq, Ord, Show)
newtype MachineCommandId = MachineCommandId (KindID.KindID "shikigami_machine_command")  deriving stock (Eq, Ord, Show)

parseMachineId :: Text -> Either Text MachineId
machineIdFromUUID :: UUID -> Either Text MachineId
machineIdText :: MachineId -> Text
newMachineId :: IO MachineId
-- and the same four functions for the other three identities

-- | 1 to 64 characters of [a-z0-9-], no leading or trailing hyphen.
newtype MachineName = MachineName Text deriving stock (Eq, Ord, Show)
parseMachineName :: Text -> Either Text MachineName
machineNameText :: MachineName -> Text

-- | Exactly 32 bytes that 'Crypto.PubKey.Ed25519.publicKey' accepts. Show renders the fingerprint.
newtype MachinePublicKey = MachinePublicKey Ed25519.PublicKey deriving stock (Eq)
parseMachinePublicKey :: ByteString -> Either Text MachinePublicKey
machinePublicKeyBytes :: MachinePublicKey -> ByteString

-- | Lowercase hex SHA-256 of the raw public key, 64 characters.
newtype KeyFingerprint = KeyFingerprint Text deriving stock (Eq, Ord, Show)
keyFingerprint :: MachinePublicKey -> KeyFingerprint
parseKeyFingerprint :: Text -> Either Text KeyFingerprint
keyFingerprintText :: KeyFingerprint -> Text

-- | SHA-256 of the gateway's DER certificate. A different type from a machine key's fingerprint.
newtype CertificateFingerprint = CertificateFingerprint ByteString deriving stock (Eq)
certificateFingerprint :: ByteString -> CertificateFingerprint          -- from DER bytes
parseCertificateFingerprint :: Text -> Either Text CertificateFingerprint  -- 64 lowercase hex characters
certificateFingerprintText :: CertificateFingerprint -> Text

-- | One-time enrollment secret: 16 random bytes as 32 lowercase hex characters.
-- No Show, no ToJSON, no FromJSON.
newtype EnrollmentCode = EnrollmentCode Text
generateEnrollmentCode :: IO EnrollmentCode
parseEnrollmentCode :: Text -> Either Text EnrollmentCode
revealEnrollmentCode :: EnrollmentCode -> Text   -- for the offer verb's one print and the Proof encoder only
newtype EnrollmentCodeDigest = EnrollmentCodeDigest Text deriving stock (Eq, Show)
enrollmentCodeDigest :: EnrollmentCode -> EnrollmentCodeDigest

data MachineStatus = Offered | AwaitingApproval | Enrolled | Revoked deriving stock (Eq, Show, Enum, Bounded)
data Platform = LinuxPlatform | DarwinPlatform | OtherPlatform deriving stock (Eq, Show, Enum, Bounded)
data ContainmentProfile = SystemdCgroupV2 !(WorkspaceCoordinate "process-properties") | NoProcessProfile deriving stock (Eq, Show)
newtype PolicyRevision = PolicyRevision (WorkspaceCoordinate "machine-policy") deriving stock (Eq, Show)
policyRevision :: WorkspaceCoordinate "machine-policy" -> PolicyRevision
policyRevisionText :: PolicyRevision -> Text

data ConnectionState
  = NeverConnected
  | Connected {since :: !UTCTime, session :: !MachineSessionId}
  | Disconnected {since :: !UTCTime, lastSession :: !MachineSessionId}
  deriving stock (Eq, Show)

data OperationClass
  = ProvisionClass | ReadClass | EditClass | ProcessClass
  | GitClass | IntegrationClass | OwnershipClass | CleanupClass
  deriving stock (Eq, Ord, Show, Enum, Bounded)

data CeilingKind = ConcurrentCommands | ProcessSeconds | OutputBytes | DiskBytes
  deriving stock (Eq, Show, Enum, Bounded)

data MachineRefusal
  = OutsidePolicy !OperationClass | WrongMachine | StaleEpoch | UnknownRepository
  | PrincipalNotApproved | UnqualifiedContainment | CeilingExceeded !CeilingKind
  | DeadlinePassed | MalformedCommand | MachineRevoked
  deriving stock (Eq, Show)
```

Every sum gets a hand-written JSON codec with a fixed kebab-case tag vocabulary (`"awaiting-approval"`, `{"kind": "systemd-cgroup-v2", "properties": …}`, `{"kind": "outside-policy", "class": "read"}`), so a stored or transmitted value is never widened by a derived encoding. Import `Shikigami.Workspace.Value` with an explicit import list (`WorkspaceCoordinate`, `workspaceCoordinate`, `workspaceCoordinateText`); its opaque `ProcessSeconds` type does not clash with the `ProcessSeconds` constructor of `CeilingKind`, because only the type is exported. This plan defines `PrincipalNotApproved` and `DeadlinePassed` now; plan 120 is the first to produce them. Adding a constructor to `MachineRefusal`, `MachineOperation` or `MachineOutcome` later is a MasterPlan Integration Points change first, because plan 122 maps each one to a central command state.

Create `packs/machine-pack/protocol/MachinePack/Bounds.hs` with every number the protocol and its users check, as named `Int` constants with a comment each: `preAuthFrameBytes = 16384` (a frame before the session is authenticated), `frameBytes = 2097152` (any frame after authentication, checked before parsing), `contentBytes = 1048576` (raw bounded content per receipt in total, and UTF-8 content per `ReplaceFile`), `ledgerRecordBytes = 2097152` (one ledger record, used by plan 120); and the session bounds this plan uses: `handshakeSeconds = 10`, `heartbeatSecondsRange = (5, 300)`, `maxSessionsRange = (1, 1024)`, `offerMinutesRange = (1, 1440)`, `registryPageRows = 64`, `receiptQueueDepth = 1024`, `backoffSecondsRange = (1, 300)`. Every later child imports these instead of writing a number.

Create `packs/machine-pack/protocol/MachinePack/Protocol.hs`. Every frame is one JSON object with an integer `format` (1) and a `frame` tag, decoded through a `keys`-style check that refuses any unexpected key, as `Shikigami.Workspace.Protocol` does. The `Show` instance of every frame, envelope and content value renders `<protected>`. No constructor name in `MachinePack.Types` or `MachinePack.Protocol` is used by another type in either module; in particular the frame is `SessionRefused`, the outcome is `RefusedByMachine`, and no other constructor contains `Refused`.

```haskell
data MachineFrame
  = Hello !HelloFrame              -- daemon -> gateway, first frame
  | Challenge !SessionNonce        -- gateway -> daemon, always sent in answer to a well-formed Hello
  | Proof !ProofFrame              -- daemon -> gateway
  | Welcome !WelcomeFrame          -- gateway -> daemon
  | SessionRefused !SessionRefusal -- gateway -> daemon, then the gateway closes
  | Heartbeat !HeartbeatSequence   -- gateway -> daemon; the daemon echoes it
  | Command !CommandEnvelope       -- gateway -> daemon (plan 122 sends them)
  | Receipt !ReceiptEnvelope       -- daemon -> gateway
  | Ack !MachineCommandId          -- gateway -> daemon: the receipt is retained centrally
  | Fence !FenceEnvelope           -- gateway -> daemon
  | FenceApplied !FenceEnvelope    -- daemon -> gateway

data HelloFrame
  = ReturningMachine {machine :: !MachineId, publicKey :: !MachinePublicKey, facts :: !MachineFacts}
  | EnrollingMachine {offer :: !EnrollmentOfferId, publicKey :: !MachinePublicKey, facts :: !MachineFacts}

-- | Recorded only after a valid proof. The policy revision is absent until plan 120.
data MachineFacts = MachineFacts {platform :: !Platform, containment :: !ContainmentProfile, policy :: !(Maybe PolicyRevision)}

newtype SessionNonce = SessionNonce ByteString        -- exactly 32 bytes; base64 on the wire
newtype MachineSignature = MachineSignature Ed25519.Signature
data ProofFrame = ProofFrame {signature :: !MachineSignature, code :: !(Maybe EnrollmentCode)}  -- code only when enrolling

data WelcomeFrame = WelcomeFrame
  {session :: !MachineSessionId, machine :: !MachineId, heartbeatSeconds :: !HeartbeatSeconds, fences :: ![FenceEnvelope]}

data SessionRefusal
  = NotAccepted                        -- every failure before a valid proof, and a wrong or expired code
  | SessionPendingApproval !MachineId  -- after a valid proof: claimed, or still awaiting approval
  | SessionRevoked                     -- after a valid proof whose key matches a revoked machine
  | SessionUnknownKey                  -- after a valid proof: no machine with that id has that key
  | SessionSuperseded                  -- the same machine opened a newer session

newtype HeartbeatSequence = HeartbeatSequence Natural
newtype HeartbeatSeconds = HeartbeatSeconds Int        -- checked against heartbeatSecondsRange

-- | The bytes the daemon signs. Domain-separated and bound to this gateway's certificate.
sessionMessage :: SessionNonce -> SessionSubject -> CertificateFingerprint -> ByteString
-- = "shikigami-machine-session/1" <> "\0" <> nonce (32 bytes) <> subject text <> "\0" <> certificate SHA-256 (32 raw bytes)
data SessionSubject = SubjectMachine !MachineId | SubjectOffer !EnrollmentOfferId

data CommandBinding = CommandBinding
  { machine :: !MachineId,
    workspace :: !WorkspaceRef,
    bindingDigest :: !(WorkspaceCoordinate "binding-digest"),
    repository :: !RepositoryId,
    base :: !(Maybe (WorkspaceCoordinate "git-object")),  -- Nothing only for Provision; later commands carry the provisioned commit
    assignment :: !AssignmentKey,
    principal :: !AgentName,        -- the declared agent name, the key the approvals file is written in
    owner :: !AgentIdentity,        -- its resolved identity
    epoch :: !(StateRevision "worker-owner"),
    origin :: !CommandOrigin
  }

-- | Who issued the command. Plan 122 derives the command's convergence key from it:
-- (operationId, attemptId) for a dispatch, operationId for a control command.
data CommandOrigin
  = ToolDispatch {operationId :: !OperationId, attemptId :: !AttemptId, claimOwner :: !ClaimOwner, generation :: !(StateRevision "execution-attempt")}
  | SiteControl {operationId :: !OperationId}   -- provisioning, fencing, write admission and cleanup issued by the central workspace host

-- | The text of the approvals entry's base: a commit or a reference. The machine resolves it in its own object store.
newtype BaseSelector = BaseSelector Text
parseBaseSelector :: Text -> Either Text BaseSelector
baseSelectorText :: BaseSelector -> Text

data CommandEnvelope = CommandEnvelope
  {commandId :: !MachineCommandId, binding :: !CommandBinding, operation :: !MachineOperation, deadline :: !UTCTime, issuedAt :: !UTCTime}

data MachineOperation
  = Provision !BaseSelector                                           -- the machine returns the resolved commit
  | ReadFile {path :: !(WorkspaceCoordinate "relative-path"), limit :: !CapturedBytes}
  | ListFiles {prefix :: !(WorkspaceCoordinate "path-prefix"), limit :: !CapturedBytes}
  | ReplaceFile !Replacement
  | LaunchProcess !RuleName !LaunchInput                               -- RuleName from Shikigami.Trust.LocalOperator.Approvals
  | ObserveProcess
  | CancelProcess
  | GitStatus
  | GitDiff {limit :: !CapturedBytes}
  | GitCommit !GitCommitRequest
  | Integrate !(NonEmpty WorkspaceRef)
  | FenceOwner !TransferIntent
  | AdmitWrite {session :: !WorkerSessionId}
  | Cleanup

operationClass :: MachineOperation -> OperationClass   -- total, no wildcard

-- | Raw bytes, at most contentBytes, base64 on the wire; decoding refuses more.
newtype BoundedContent = BoundedContent ByteString

-- | Declared here exactly as plan 121 specifies them (the MasterPlan forbids shipping
-- placeholders on the wire). Plan 121 owns their meaning and the bounding helpers; this
-- plan declares the types, their checked constructor and their strict codecs.
data LaunchInput = LaunchInput
  { seconds :: !Natural,     -- requested run time, 1 .. ceilings.processSeconds
    outputBytes :: !Natural  -- requested prefix bound, 1 .. contentBytes
  }

mkLaunchInput :: Natural -> Natural -> Either Text LaunchInput

-- | The bounded stdout and stderr prefixes of one process; together at most contentBytes.
data ProcessOutput = ProcessOutput {stdout :: !OutputPrefix, stderr :: !OutputPrefix}

data OutputPrefix = OutputPrefix {bytes :: !BoundedContent, truncation :: !OutputTruncation}

data MachineOutcome
  = Provisioned {commit :: !(WorkspaceCoordinate "git-object"), instructions :: !InstructionBundle}  -- the resolved base and the workspace's instruction bundle
  | FileRead {digest :: !(WorkspaceCoordinate "content-digest"), content :: !BoundedContent, truncation :: !OutputTruncation}
  | FilesListed {paths :: ![WorkspaceCoordinate "relative-path"], truncation :: !OutputTruncation}
  | FileReplaced !FileReceipt
  | ProcessObserved !ProcessView !ProcessOutput
  | GitObserved {head :: !(WorkspaceCoordinate "git-object"), changed :: ![WorkspaceCoordinate "relative-path"], diff :: !(Maybe BoundedContent)}
  | GitCommitted !GitCandidate
  | Integrated {commit :: !(WorkspaceCoordinate "git-object"), conflicts :: ![WorkspaceCoordinate "relative-path"]}
  | Fenced !FenceOutcome
  | WriteAdmitted !Bool
  | CleanedUp
  | RefusedByMachine !MachineRefusal
  | Unresolved

data ReceiptEnvelope = ReceiptEnvelope {commandId :: !MachineCommandId, binding :: !CommandBinding, outcome :: !MachineOutcome}

-- | A machine retains, per workspace, the greatest fencedBelow it has applied, which is the
-- successor's epoch. A command whose epoch is below it is refused with StaleEpoch.
data FenceEnvelope = FenceEnvelope
  {workspace :: !WorkspaceRef, fencedBelow :: !(StateRevision "worker-owner"), transfer :: !OperationId}

data FramePhase = BeforeAuthentication | Authenticated
data FrameError = FrameTooLarge | FrameMalformed | FrameUnsupportedFormat | FrameContentTooLarge
encodeFrame :: FramePhase -> MachineFrame -> Either FrameError ByteString   -- refuses a frame above its bound
decodeFrame :: FramePhase -> ByteString -> Either FrameError MachineFrame   -- length checked before parsing
validCommand :: CommandEnvelope -> Bool   -- ReplaceFile content within contentBytes; deadline after issuedAt; base Nothing exactly for Provision
validReceipt :: ReceiptEnvelope -> Bool   -- bounded content totals at most contentBytes; ProcessObserved also passes validView
```

The payload types are the existing ones; no second edit, process, Git or fence vocabulary is introduced. A machine site's central host holds none of the repository's objects, so `Provision` carries the approvals entry's base text and the machine answers `Provisioned` with the commit it resolved and the workspace's instruction bundle (`AGENTS.md` and its relatives, bounded by `mkInstructionBundle`'s existing 64 entries and 65536 bytes); every later command carries `base = Just` that commit. `validCommand` also requires `base` to be `Nothing` exactly for `Provision`. `FileRead`, `GitObserved` and `ProcessOutput` (through `OutputPrefix.bytes`) carry content as `BoundedContent`, and one receipt's bounded content totals at most `contentBytes` raw bytes, so a maximal receipt (1 MiB as base64 is about 1.34 MiB, plus the bundle and envelope) fits in a 2 MiB frame. Plan 121 gives the operations their behavior; changing a payload is a recorded MasterPlan change.

Create `packs/machine-pack/src/MachinePack/Setting.hs` with the pack's two settings, both `JsonSetting` with `whenAbsent = Nothing` and a `validate` that decodes the typed value strictly (unknown fields refused):

```haskell
machinesGatewayKey, machinesDaemonKey :: Text
machinesGatewayKey = "machines.gateway"   -- environment SHIKIGAMI_MACHINES_GATEWAY
machinesDaemonKey = "machines.daemon"     -- environment SHIKIGAMI_MACHINES_DAEMON

data GatewaySettings = GatewaySettings
  { bind :: !Text,                   -- interface to listen on, e.g. "0.0.0.0"
    port :: !Int,                    -- 1..65535, default 8443
    certificate :: !FilePath,        -- absolute path to the PEM certificate
    privateKey :: !FilePath,         -- absolute path to the PEM private key (mode 0600)
    heartbeatSeconds :: !HeartbeatSeconds,   -- default 30
    maxSessions :: !Int              -- 1..1024, default 256
  }

data DaemonSettings = DaemonSettings
  { stateDirectory :: !FilePath,     -- absolute; mode 0700
    approvals :: !(Maybe FilePath),  -- the local-operator approvals file; read by plan 120, unused here
    gatewayHost :: !Text,
    gatewayPort :: !Int,
    gatewayFingerprint :: !CertificateFingerprint
  }

gatewaySettingsFrom :: PackSettings -> Maybe GatewaySettings
daemonSettingsFrom :: PackSettings -> Maybe DaemonSettings
```

Create `packs/machine-pack/src/MachinePack.hs` exporting `machinePack :: FlowPack` with `name = "machines"`, `settings = [gatewaySetting, daemonSetting]` and every other field empty (`adminVerbs` is filled in Milestone 2; the site registration is added by plan 122). Compose it in the Kikan distribution: in `packs/kikan-shikigami/kikan-shikigami.cabal` add `machine-pack` to the `common` stanza's `build-depends`, and in `packs/kikan-shikigami/src-shared/Packs.hs` import `MachinePack (machinePack)` and append it to `packs`. `packs/examples-distribution` is not changed.

Create the distribution `packs/machine-distribution/machine-distribution.cabal`, modeled on `packs/examples-distribution/examples-distribution.cabal`: no library, and in this milestone one executable, `shikigami-machine-admin` (`app/admin/Main.hs`, `main = runAdminWith [machinePack]`, depending on `machine-pack` and `shikigami-server` as `shikigami-examples` does). Milestone 3 adds `shikigami-machine-gateway`, `shikigami-machine` and the test suite; plan 122 adds `shikigami-machine-agent-run` and `shikigami-machine-worker`. Add `packs/machine-pack` and `packs/machine-distribution` to `packages:` in `cabal.project`. Register the admin command's help as a public surface: in `api-baseline/surfaces.dhall` add an entry `cli-shikigami-machine-admin` modeled on `cli-shikigami-agent-run` (`stability = S.Stability.Provisional`, the same add-only rule, `S.Check.CliHelp {executable = "shikigami-machine-admin", verbs = [[] : List Text, ["machines"]], goldens = "api-baseline/goldens/cli"}` with the `machines` subcommands added to `verbs` in Milestone 2, `freeze = S.Freeze.Declaration`), and pin it with `just api-baseline-pin cli-shikigami-machine-admin` after building it. `just api-baseline` compares the help of already-built executables, so they must be built first: the comment above the `api-baseline` recipe in `justfile` (`cabal build api-baseline shikigami shikigami-agent-run shikigami-core`) and the build line in `docs/architecture/api-baseline.md` (`cabal build exe:api-baseline exe:shikigami exe:shikigami-agent-run exe:shikigami-local shikigami-core kikan-shikigami-binding`) name them. In this milestone add `shikigami-machine-admin` (`exe:shikigami-machine-admin` in the document) to both; Milestone 3 adds `shikigami-machine` the same way when that executable and its surface exist. No CI workflow runs `just api-baseline` (`rg -n api-baseline justfile .github` finds only the recipe), so these two lines are the whole build list.

Extend the kernel boundary check so the SDK-only rule reaches `protocol`. Today `outOfCoreViolations` in `shikigami-core/test/Shikigami/KernelBoundarySpec.hs` checks only a pack's main library (`PackEscapesSdk`) and its `bodies` sublibrary (`BodyEscapesFlowSdk`), so `machine-pack:protocol` could depend on `shikigami-core` unnoticed. Add a constructor `SdkSublibraryEscapesSdk !Text !Text !Text` (pack, sublibrary, dependency) to `KernelViolation` with a rendered message in the style of the others. In `outOfCoreViolations`, compute the sublibraries the main library reaches: every main-library dependency written `<package.name>:<sublibrary>`, followed transitively through those sublibraries' own dependencies of the same form. Hold each such sublibrary to the main library's rule (a `shikigami-*` dependency other than `shikigami-core:flow-sdk` and `shikigami-core:pack-sdk`, or a package in `forbiddenInLightPackages`, is a violation); a dependency on the package itself or another reached sublibrary is allowed. Sublibraries the main library does not reach (`gateway`, `daemon`, the Kikan binding's `intake`) stay unchecked. Add a test case beside "a pack depends on the SDK only, keeps bodies on flow-sdk, ships tests and no executable": a planted `OutOfCorePackage "flow-pack-ledger"` whose main library depends on `flow-pack-ledger:protocol`, whose `protocol` depends on `shikigami-core` and `flow-pack-ledger:wire`, whose `wire` depends on `warp`, and whose unreached `gateway` depends on `shikigami-workers` yields exactly `[SdkSublibraryEscapesSdk "flow-pack-ledger" "protocol" "shikigami-core", SdkSublibraryEscapesSdk "flow-pack-ledger" "wire" "warp"]`; the same package with `protocol` on the SDKs only and `wire` removed yields none. The real-tree case then covers `machine-pack`. This is a test-only change to the kernel's fitness check; it changes no kernel module.

Write `packs/machine-pack/test/MachinePack/TypesSpec.hs` (group "machine vocabulary"), `ProtocolSpec.hs` (group "machine protocol") and `PackSpec.hs`, registered in `test/Main.hs` and `other-modules`. Create `tests/types/machine-values.py` following `tests/types/watchdog-values.py`: it locates the `machine-pack` `lib` unit in `dist-newstyle/cache/plan.json` and proves that `MachineId`, `EnrollmentOfferId`, `MachineSessionId`, `MachineCommandId`, `MachineName`, `MachinePublicKey`, `KeyFingerprint`, `CertificateFingerprint`, `EnrollmentCode`, `PolicyRevision`, `SessionNonce` and `BoundedContent` cannot be built by constructor, `coerce`, `Generic` or `fromString`, and that `EnrollmentCode` has no `Show`, `ToJSON` or `FromJSON` instance. Add `machine-pack` to the `cabal build` line of the `domain-value-types` recipe in `justfile` and a line `python3 tests/types/machine-values.py`.

Write the first initiative ADR in this milestone, because this is where the decision is encoded: the next free number at implementation time (0137 when this plan was revised; check `ls docs/adr` first), titled along the lines of "Machines prove an Ed25519 key per session over a pinned gateway certificate". It records the identity and session-binding decisions: a machine-held key, a pinned gateway certificate instead of mutual TLS, the domain-separated signed message, the always-challenge rule with no registry change or specific refusal before a valid proof, one session per machine, and revocation as a terminal registry status. Add it to `docs/adr/README.md`'s index.

### Milestone 2: The registry and the enrollment verbs

At the end of this milestone the registry tables exist, every change to them goes through `MachinePack.Store`, and a distribution's admin command can offer, approve and revoke machines against a database.

Run `just new-migration machine-registry` from the repository root. It allocates the next number (the manifest ends at `0055-repository-evidence-reads.sql` today, so it would be `0056` if nothing lands first), creates the file under `shikigami-migrations/sql-migrations/` and appends it to `manifest`. Write idempotent, schema-qualified DDL:

```sql
CREATE TABLE IF NOT EXISTS shikigami.machines (
  machine_id text PRIMARY KEY,
  name text NOT NULL UNIQUE,
  status text NOT NULL CHECK (status IN ('offered', 'awaiting-approval', 'enrolled', 'revoked')),
  key_fingerprint text UNIQUE,
  public_key bytea CHECK (public_key IS NULL OR octet_length(public_key) = 32),
  platform text,
  containment jsonb,
  policy_revision text,
  enrolled_at timestamptz,
  revoked_at timestamptz
);

CREATE TABLE IF NOT EXISTS shikigami.machine_enrollments (
  offer_id text PRIMARY KEY,
  name text NOT NULL,
  code_digest text NOT NULL UNIQUE,
  expires_at timestamptz NOT NULL,
  claimed_at timestamptz,
  approved_by text,
  approved_at timestamptz,
  machine_id text NOT NULL REFERENCES shikigami.machines (machine_id)
);

CREATE TABLE IF NOT EXISTS shikigami.machine_sessions (
  session_id text PRIMARY KEY,
  machine_id text NOT NULL REFERENCES shikigami.machines (machine_id),
  gateway_instance text NOT NULL,
  opened_at timestamptz NOT NULL,
  closed_at timestamptz,
  close_reason text CHECK (close_reason IN ('superseded', 'revoked', 'heartbeat-missed', 'daemon-closed', 'gateway-stopping')),
  CHECK ((closed_at IS NULL) = (close_reason IS NULL))
);

CREATE UNIQUE INDEX IF NOT EXISTS machine_sessions_one_open
  ON shikigami.machine_sessions (machine_id) WHERE closed_at IS NULL;
```

Append the new file's checksum line to `shikigami-migrations/sql-migrations/migrations.lock` (the line is the lowercase SHA-256 hex, two spaces and the file name, exactly what `shasum -a 256 <file>` prints when run inside that directory), and regenerate `shikigami-migrations/expected-schema.txt` by running the migrations suite once with `SHIKIGAMI_REGENERATE_EXPECTED_SCHEMA=1`. Review the schema diff: it must contain only the three tables and the index. Add a row for `machine-pack` to the pack table in `docs/architecture/packages.md` naming these tables and the migration number.

Create `packs/machine-pack/src/MachinePack/Store.hs`, following `packs/flow-pack-watchdog/src/FlowPack/Watchdog/Store.hs` for hasql statements. Every function is a `Transaction` returning `Either MachineStoreError`; every change is a conditional transition on the current status (`UPDATE … WHERE status = 'awaiting-approval'`, checked by affected rows); every read decodes inside the transaction and returns `MachineCorrupt` (which the caller treats as a condemned transaction) for an unknown status, a malformed `containment` value, a key of the wrong length or a fingerprint that does not match the stored key. Identities are minted in IO by the caller and passed in; nothing is minted in SQL. `Revoked` is terminal: no statement moves a revoked row.

```haskell
data MachineStoreError
  = NameTaken | OfferMissing | OfferExpired | OfferAlreadyClaimed | CodeMismatch | KeyAlreadyEnrolled
  | MachineMissing | NotAwaitingApproval | FingerprintMismatch | MachineIsRevoked | MachineCorrupt !Text
  deriving stock (Eq, Show)

data MachineRecord = MachineRecord
  { id :: !MachineId, name :: !MachineName, status :: !MachineStatus,
    fingerprint :: !(Maybe KeyFingerprint), publicKey :: !(Maybe MachinePublicKey),
    platform :: !(Maybe Platform), containment :: !(Maybe ContainmentProfile), policy :: !(Maybe PolicyRevision),
    enrolledAt :: !(Maybe UTCTime), revokedAt :: !(Maybe UTCTime) }

data OfferRecord = OfferRecord {offer :: !EnrollmentOfferId, machine :: !MachineId, name :: !MachineName, expiresAt :: !UTCTime}

newtype OperatorLabel = OperatorLabel Text          -- 1..64 printable characters
newtype GatewayInstance = GatewayInstance Text      -- "<hostname>/<UUIDv7 minted at gateway start>"

data SessionCloseReason = ClosedSuperseded | ClosedRevoked | ClosedHeartbeatMissed | ClosedByDaemon | ClosedGatewayStopping

data SessionAdmission
  = SessionOpened {session :: !MachineSessionId, superseded :: !(Maybe MachineSessionId)}
  | SessionKeyUnknown                    -- no such machine, or its stored key differs
  | SessionAwaiting !MachineId            -- the key matches a machine awaiting approval
  | SessionOfRevokedMachine               -- the key matches a revoked machine

offerEnrollmentTx :: MachineId -> EnrollmentOfferId -> MachineName -> EnrollmentCodeDigest -> UTCTime -> UTCTime -> Transaction (Either MachineStoreError OfferRecord)
claimEnrollmentTx :: EnrollmentOfferId -> EnrollmentCodeDigest -> MachinePublicKey -> MachineFacts -> UTCTime -> Transaction (Either MachineStoreError MachineRecord)
approveMachineTx :: MachineName -> KeyFingerprint -> OperatorLabel -> UTCTime -> Transaction (Either MachineStoreError MachineRecord)
revokeMachineTx :: MachineName -> UTCTime -> Transaction (Either MachineStoreError MachineRecord)
recordSessionOpenedTx :: MachineSessionId -> MachineId -> MachinePublicKey -> MachineFacts -> GatewayInstance -> UTCTime -> Transaction (Either MachineStoreError SessionAdmission)
recordSessionClosedTx :: MachineSessionId -> SessionCloseReason -> UTCTime -> Transaction (Either MachineStoreError ())
sessionIsOpenTx :: MachineSessionId -> Transaction (Either MachineStoreError (Maybe SessionCloseReason))   -- Nothing while open; an addition beyond the contract's list, used by the gateway's heartbeat
inspectMachineTx :: MachineName -> Transaction (Either MachineStoreError (Maybe (MachineRecord, ConnectionState)))
inspectMachinePageTx :: Maybe MachineName -> Transaction (Either MachineStoreError [(MachineRecord, ConnectionState)])
```

`offerEnrollmentTx` inserts the `Offered` machine row and its offer in one transaction and returns `NameTaken` for a duplicate name. `claimEnrollmentTx` locks the offer row, refuses a missing offer, a digest that differs (`CodeMismatch`), an expired offer and a claimed offer; it stores the key, fingerprint and facts and moves the machine to `AwaitingApproval`. A repeated claim with the same digest and the same key returns the existing record (a daemon that crashed after sending its proof can rerun `enroll`); the same digest with a different key returns `OfferAlreadyClaimed`; a key already enrolled on another machine returns `KeyAlreadyEnrolled` (the fingerprint column is unique). `approveMachineTx` requires `AwaitingApproval` and the exact fingerprint and moves to `Enrolled`. `revokeMachineTx` moves any non-revoked status to `Revoked`, records the time and, in the same transaction, closes the machine's open session with `ClosedRevoked`; revoking a revoked machine returns the record unchanged. `recordSessionOpenedTx` locks the machine row; when the row exists, is `Enrolled` and holds the presented key, it closes any open session for that machine with `ClosedSuperseded`, inserts the new open row, updates the platform, containment and policy revision from the facts, and returns `SessionOpened` naming the superseded session. Otherwise it changes nothing and returns which of the other three answers applies; it never reveals a status for a key that does not match. The partial unique index makes a second open row for one machine impossible even if two gateway instances race. `recordSessionClosedTx` is idempotent. `sessionIsOpenTx` is the one-row read the gateway runs at every heartbeat; it is an addition to the contract's function list, needed for the supersession and revocation checks. `ConnectionState` is derived from the newest session row: open is `Connected`, closed is `Disconnected`, none is `NeverConnected`. `inspectMachinePageTx` returns at most `registryPageRows` rows ordered by name after the cursor.

Create `packs/machine-pack/src/MachinePack/Admin.hs` and set `adminVerbs = [machinesVerb]` in `machinePack`. The verb `machines` has three subcommands, each running through `AdminContext.runStore` and `runTransaction` from `Shikigami.Pack.Sdk`, printing one JSON object with `--json` and a short line otherwise, and exiting nonzero on a store error with the error's name:

- `machines offer --name <name> [--expires-minutes 15] --json` mints the machine and offer ids, generates the code, stores only its digest and prints `{"machine": "<name>", "machineId": …, "offerId": …, "code": …, "expiresAt": …}`. This is the only place the code is ever printed.
- `machines approve <name> --fingerprint <hex> --operator <label> --json` prints the enrolled record.
- `machines revoke <name> --json` prints the revoked record.

Write `packs/machine-pack/test/MachinePack/StoreSpec.hs` (group "machine registry") and `AdminSpec.hs` (group "machine admin verbs") using `Shikigami.Migrations.TestSupport.withShikigamiMigratedSuite`.

### Milestone 3: Roles, gateway, daemon and the session check

At the end of this milestone the two executables exist, the session check passes between two processes, and an operator can follow `docs/operations/machines.md` to enroll a second real machine.

Kernel changes, all in `shikigami-core/src/Shikigami/App/Config.hs` and `shikigami-core/src/Shikigami/App/Config/Load.hs`. Add `MachineGatewayRole` and `MachineDaemonRole` to `Role`, after `EventConsumerRole`. `roleBinary` gives `"shikigami-machine-gateway"` and `"shikigami-machine"`. `defaultHealthPort` gives `Just (Port 8095)` for the gateway and `Nothing` for the daemon, which serves no probes. Declare `machinesGatewaySettingKey = stableKey "machines.gateway"` and `machinesDaemonSettingKey = stableKey "machines.daemon"` beside the other keys; the kernel names the key text only, as it names the Kikan consumers' binaries, and imports nothing from the pack. `roleRequiredKeys MachineGatewayRole = [databaseConnectionStringKey, machinesGatewaySettingKey]` and `roleRequiredKeys MachineDaemonRole = [machinesDaemonSettingKey]`. In `missingRequirements`, replace the final `otherwise = True` with a lookup in `config.packSettings` (`isJust (packSettingValue (renderKey key) config.packSettings)`), so a required pack key is satisfied exactly when a composed pack supplied it; the two kernel keys keep their existing cases. Add `roleForbidsKey :: Role -> Key -> Bool`, false for every role but `MachineDaemonRole`, which forbids `database.connection_string`, every key under `kafka.` and every key under `credentials.providers.` (a prefix test on the rendered key, so a key added later under those prefixes is forbidden without an edit). Add and export `roleForbiddenEnvironment :: Role -> [Text]`, the names of the `kernelEnvironmentBindings` variables whose key the role forbids; for the daemon these are `PG_CONNECTION_STRING`; `SHIKIGAMI_KAFKA_BROKER`, `SHIKIGAMI_KAFKA_ACTIVITY_TOPIC`, `SHIKIGAMI_KAFKA_EVENTS_TOPIC`, `SHIKIGAMI_KAFKA_STREAM_GROUP`, `SHIKIGAMI_KAFKA_EVENTS_GROUP`, `SHIKIGAMI_KAFKA_INCLUDE_AGENT_ACTORS` and `SHIKIGAMI_KAFKA_DEAD_LETTER_QUEUE`; and `ANTHROPIC_API_KEY`, `OPENAI_API_KEY` and `TYPESAFE_API_KEY`. In `appConfigRunWith`, after `missingRequirements`, refuse with `resolutionExitCode` (4) and a message naming each forbidden key (and, when it came from the environment, the variable) that a file, the environment or the command line supplied, read from the resolution report (`reportOf result`, the data `--explain-config` prints); a default never counts as supplied. Because this runs before diagnostics, `--check-config` reports it. Update `shikigami-core/test/Shikigami/AppConfigSpec.hs`: the port case becomes `[8091, 8092, 8093, 8094, 8095]`, the database-requiring list gains `MachineGatewayRole`, and new cases cover a missing and a supplied pack key; a forbidden key supplied by the environment for each family (`PG_CONNECTION_STRING`, `SHIKIGAMI_KAFKA_BROKER`, `ANTHROPIC_API_KEY`), each refused with exit 4 under `--check-config`; a forbidden key supplied by a configuration file; a forbidden key left at its default; and `roleForbiddenEnvironment MachineDaemonRole` equal to the eleven names above. Add the gateway's row to the probe-port table in `docs/operations/configuration.md`.

Create `packs/machine-pack/gateway/MachinePack/Gateway.hs` in a new `library gateway` stanza (`visibility: public`) of `machine-pack.cabal`; plan 122 adds `MachinePack.Relay` to the same stanza. Its Shikigami dependencies are `machine-pack`, `machine-pack:protocol`, `shikigami-core`, `shikigami-core:inspection`, `shikigami-migrations` and `shikigami-workers`. Add `warp-tls` to its `build-depends` with the bound verified on Hackage, and pin it and `tls-session-manager` in `cabal.project`'s `constraints:` to the versions `cabal build all --dry-run` selects, as the pack-only `kafka-effectful` is pinned. The module exports `machineGatewayRoleInfo :: [FlowPack] -> RoleInfo` (role `MachineGatewayRole`, `packSettings = concatMap (.settings) packs`), `runGateway`, and the record later plans fill:

```haskell
data GatewayHooks = GatewayHooks
  { pendingFences :: !(MachineId -> IO [FenceEnvelope]),                       -- sent in Welcome
    onReceipt :: !(MachineSessionId -> ReceiptEnvelope -> IO (Maybe MachineCommandId)),  -- Just id: send Ack
    onFenceApplied :: !(MachineSessionId -> FenceEnvelope -> IO ()),
    onSessionStarted :: !(MachineId -> MachineSessionId -> (MachineFrame -> IO ()) -> IO ())  -- after FenceApplied for every Welcome fence; plan 122 starts delivery here
  }
noGatewayHooks :: GatewayHooks   -- no fences, never acks, ignores receipts, delivers nothing
```

`runGateway` resolves `machines.gateway`, opens the store the way `Kikan.Shikigami.Binding.Intake.Role` does (`requireDatabaseUrl`, `verifyShikigamiMigrations`, the observed store), mints its `GatewayInstance`, reads the certificate file and computes its `CertificateFingerprint` from the leaf's DER bytes, starts `serveProbesWith` on the role's probe port (ready means the database answers), and serves one WebSocket route with Warp through `runTLS (tlsSettings certificate privateKey)` and `websocketsOr`; any other path answers 404. Set the WebSocket connection's message size limit to `frameBytes` through the `websockets` connection options (check the exact option names in the `websockets` 0.13.0.0 source) so no message larger than that is ever buffered. For each connection:

1. Refuse the connection with `NotAccepted` if the instance already holds `maxSessions` connections, authenticated or not. Read one frame within `handshakeSeconds`, decoded with `BeforeAuthentication` (at most `preAuthFrameBytes`). Anything but a well-formed `Hello` closes the connection with `NotAccepted`.
2. Always answer `Challenge` with 32 fresh bytes from `crypton`'s `getRandomBytes`. Nothing has been read from or written to the registry yet.
3. Read `Proof` within `handshakeSeconds` and verify the signature over `sessionMessage nonce subject ownFingerprint` with the public key from `Hello`. An invalid or late proof, a malformed frame, or a proof on any connection other than the one that received that nonce, answers `NotAccepted` and closes. Still nothing has touched the registry.
4. Only now consult the registry. For `EnrollingMachine` with a code, call `claimEnrollmentTx`; on success answer `SessionPendingApproval machineId`, and on any error answer `NotAccepted` (a wrong, expired or reused code reveals nothing). For `ReturningMachine`, mint a session id and call `recordSessionOpenedTx`; `SessionKeyUnknown` answers `SessionUnknownKey`, `SessionAwaiting id` answers `SessionPendingApproval id`, `SessionOfRevokedMachine` answers `SessionRevoked`, and `SessionOpened` answers `Welcome` with the configured heartbeat seconds and `pendingFences machine` (empty with `noGatewayHooks`).
5. After `Welcome`, decode frames with `Authenticated`. Send `Heartbeat n` every interval; before each, run `sessionIsOpenTx` and close with `SessionSuperseded` or `SessionRevoked` when the row is closed, so a revocation or a newer session ends this one within one interval. Close with `ClosedHeartbeatMissed` after two unanswered heartbeats. Pass `Receipt` and `FenceApplied` to the hooks and send `Ack` when `onReceipt` returns an id. Any other frame closes the session. On every close, call `recordSessionClosedTx` with the reason; on shutdown, close every open session with `ClosedGatewayStopping`.

Logs carry the event (`machine.gateway.session.opened`, `.refused`, `.closed`, `.heartbeat-missed`), the machine name and session id when known, and the refusal or close class. They never carry key bytes, nonces, signatures, codes, code digests or certificate material.

Create a `library daemon` stanza (`visibility: public`) holding `MachinePack.Identity`, `MachinePack.Client` and `MachinePack.Daemon`; plans 120 and 121 add `MachinePack.Policy`, `MachinePack.Ledger` and `MachinePack.Host` to it, and `shikigami-core:local-host` when they need it. Its Shikigami dependencies are `machine-pack`, `machine-pack:protocol` and `shikigami-core`; it must not depend on `shikigami-workers`, and the main library depends on neither this stanza nor `gateway`.

`packs/machine-pack/daemon/MachinePack/Identity.hs` owns the state directory. It creates the directory with mode 0700 if absent and refuses one that is group- or world-accessible or not owned by the current user. It writes the 32-byte Ed25519 secret key to `key` (mode 0600) and `identity.json` (`{"format": 1, "offer" or "machine": …, "publicKey": …, "gatewayFingerprint": …}`) by writing a temporary file, `fsync`, rename and `fsync` of the directory. It refuses to overwrite an existing key. `MachinePack.Identity` holds only the private key, the machine id and the gateway pin; the per-workspace fences, provisioned commits and per-command records belong to plan 120's `MachinePack.Ledger`, which reads this identity and defines no second one.

`packs/machine-pack/daemon/MachinePack/Client.hs` owns one session. It opens a TCP connection to the configured host and port, runs a `tls` client handshake whose `onServerCertificate` hook computes the SHA-256 of the leaf certificate's DER bytes (`Data.X509.encodeSignedObject` from `crypton-x509`) and refuses unless it equals the pinned fingerprint (no certificate-authority or hostname check is performed; the pin replaces both), and runs the WebSocket client over that TLS stream with `websockets`' `runClientWithStream`. It sends `Hello`, signs the `Challenge`, and on `Welcome` calls `onFence` for every listed fence and sends `FenceApplied` for each, then calls `onSessionOpened` with the session id, before it handles any other frame. It answers every `Heartbeat` with the same sequence number. Callbacks never block the receive loop: they record and enqueue.

```haskell
data MachineSessionHandler = MachineSessionHandler
  { onSessionOpened :: !(MachineSessionId -> IO ()),   -- after the Welcome fences are applied; plan 121 resends unacknowledged receipts here
    onCommand :: !(CommandEnvelope -> IO ()),
    onFence :: !(FenceEnvelope -> IO ()),
    onAck :: !(MachineCommandId -> IO ())
  }

data MachineClient = MachineClient
  { sendReceipt :: !(ReceiptEnvelope -> IO ()),   -- enqueue; blocks only when receiptQueueDepth receipts wait
    sessions :: !(IO ())                         -- run sessions until revoked, unknown, or interrupted
  }

-- | Close the current session, if any, with a normal WebSocket close; `sessions` then
-- reconnects after the usual backoff and sends a fresh Hello. Plan 120's reload uses it
-- so that the next Hello reports the new policy revision.
endSession :: MachineClient -> IO ()

refusingHandler :: MachineClient -> MachineSessionHandler   -- onSessionOpened does nothing; answers every command with RefusedByMachine MalformedCommand
```

Receipts wait in a bounded queue (`receiptQueueDepth`) until a session exists and are sent after the `Welcome` fences. Plan 121 also resends every unacknowledged receipt from its ledger from `onSessionOpened`; the gateway's settlement is idempotent (plan 122), so a duplicate is harmless. Reconnection backs off from 1 second, doubling to a 300-second ceiling with full jitter, and resets after a `Welcome`. `SessionPendingApproval` keeps backing off (the operator may approve later); `SessionSuperseded` reconnects after backoff and logs loudly, since two daemons share one identity; `SessionRevoked` and `SessionUnknownKey` stop and exit nonzero; `NotAccepted` keeps backing off. `endSession` is idempotent and does nothing when no session is open; a reconnection after `endSession` waits the initial one-second backoff, not the grown one.

`packs/machine-pack/daemon/MachinePack/Daemon.hs` exports `machineDaemonRoleInfo :: [FlowPack] -> RoleInfo` (role `MachineDaemonRole`) with two subcommands. `shikigami-machine enroll --offer <offer-id>` reads the code from standard input (so it never appears in a process listing), creates the identity, prints the key fingerprint once, sends `EnrollingMachine` with `NoProcessProfile`, no policy revision and the platform from `System.Info.os`, records the machine id from `SessionPendingApproval` in `identity.json`, and exits 0; any other answer exits 12. `shikigami-machine run` loads the identity, refuses a missing or unreadable key and a pinned fingerprint that differs from the setting (re-pinning is re-enrollment in this delivery), and runs `sessions` with `refusingHandler` until interrupted (exit 0), revoked (exit 10) or unknown (exit 11).

Add to `packs/machine-distribution/machine-distribution.cabal` the `executable shikigami-machine-gateway` (`app/gateway/Main.hs`, `main = runRole (machineGatewayRoleInfo [machinePack])`, wrapped in `withGracefulShutdown` from `Shikigami.Workers.Shutdown` as the Kikan consumers are), the `executable shikigami-machine` (`app/machine/Main.hs`, `main = runRole (machineDaemonRoleInfo [machinePack])`), and `test-suite machine-distribution-test` with `build-tool-depends` on both executables so `cabal test` puts them on `PATH`. Add a provisional `cli-shikigami-machine` entry to `api-baseline/surfaces.dhall` as Milestone 1 did for the admin command (`verbs = [[] : List Text, ["enroll"], ["run"]]`), add `shikigami-machine` to the `justfile` comment and the `docs/architecture/api-baseline.md` build line that Milestone 1 extended, and pin it with `just api-baseline-pin cli-shikigami-machine`. A distribution that needs a gateway sharing its own configuration file and packs can build one from `machineGatewayRoleInfo packs`, as the Kikan distribution builds its consumers; this plan builds only these.

Write `packs/machine-distribution/test/Main.hs` with the group "session check". It generates a throwaway self-signed P-256 certificate and key for `127.0.0.1` in a temporary directory with `crypton-x509`'s `objectToSignedExact` (or, if that proves awkward, with a fixture created once by the operations doc's `openssl` command and committed under `test/fixtures/` with a comment that it is test-only). It obtains a migrated database from `shikigami-migrations:test-support`, starts `shikigami-machine-gateway` as a child process with `PG_CONNECTION_STRING`, `SHIKIGAMI_MACHINES_GATEWAY` (heartbeat 5 seconds, a free loopback port) and `SHIKIGAMI_HEALTH_PORT` set to a free port, and runs `shikigami-machine` as further child processes with every variable in `roleForbiddenEnvironment MachineDaemonRole` removed from their environment (`PG_CONNECTION_STRING`, the seven `SHIKIGAMI_KAFKA_*` variables, `ANTHROPIC_API_KEY`, `OPENAI_API_KEY` and `TYPESAFE_API_KEY`). It also drives `endSession` through a small test driver over `MachinePack.Client`. It drives the registry through `MachinePack.Store`, reads the daemon's and gateway's standard error, and uses a raw frame client built from `MachinePack.Protocol` for the refusal cases. The cases are listed under Validation and Acceptance.

Write the second initiative ADR in this milestone, when the role that enforces it lands: the next free number, titled along the lines of "The machine daemon is a thin executor that holds no central credential". It records that the daemon keeps only its key, identity, policy, fence ledger and unacknowledged receipts; that every reservation, epoch, receipt row and attempt stays in the central PostgreSQL stores; that `MachineDaemonRole` refuses `database.connection_string`, `kafka.*` and `credentials.providers.*` keys, and `--check-config` reports the same refusal; and that it supersedes the 2026-11-04 decision to put the daemon in `shikigami-workers` together with ADR 0135. Add it to `docs/adr/README.md`.

Write `docs/operations/machines.md` (and link it from `docs/operations/README.md`). It explains what an enrolled machine is in this delivery (identity and session only, no workspace operations until plans 120–122), and then walks an operator through real use:

The gateway certificate. Because the daemon pins the certificate's SHA-256 instead of trusting a certificate authority, a self-signed certificate is the normal choice. With OpenSSL 3 (on macOS the system `openssl` is LibreSSL; use `nix shell nixpkgs#openssl` first):

```bash
mkdir -p ~/.config/shikigami/gateway && cd ~/.config/shikigami/gateway
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
  -keyout gateway.key -out gateway.crt -days 825 \
  -subj "/CN=shikigami-machine-gateway" \
  -addext "subjectAltName=DNS:gateway.internal,IP:192.0.2.10"
chmod 600 gateway.key
openssl x509 -in gateway.crt -outform DER | openssl dgst -sha256 -r | cut -d' ' -f1
```

The last line prints the 64-character fingerprint that every machine's `machines.daemon.gatewayFingerprint` must equal. Replacing the certificate changes the fingerprint; in this delivery each machine must then be revoked and re-enrolled, so choose a long validity and keep the key safe. The document then covers the gateway settings and start command, `machines offer`, carrying the offer id and code to the machine, `shikigami-machine enroll`, comparing fingerprints and `machines approve`, `shikigami-machine run` (under `launchd` or `systemd --user` for real use), `machines revoke`, the exit statuses, the log events, and the rule that the daemon refuses `database.connection_string`, `kafka.*` and `credentials.providers.*`: its configuration file must not set them and its environment must hold none of `PG_CONNECTION_STRING`; `SHIKIGAMI_KAFKA_BROKER`, `SHIKIGAMI_KAFKA_ACTIVITY_TOPIC`, `SHIKIGAMI_KAFKA_EVENTS_TOPIC`, `SHIKIGAMI_KAFKA_STREAM_GROUP`, `SHIKIGAMI_KAFKA_EVENTS_GROUP`, `SHIKIGAMI_KAFKA_INCLUDE_AGENT_ACTORS` and `SHIKIGAMI_KAFKA_DEAD_LETTER_QUEUE`; and `ANTHROPIC_API_KEY`, `OPENAI_API_KEY` and `TYPESAFE_API_KEY`. The document gives the `machine_env` shell function from the walk-through below and uses it for every daemon command, notes that `nix develop` exports `PG_CONNECTION_STRING`, and, for `launchd` and `systemd --user`, says to list only the daemon's own variables in the unit rather than inherit a login environment. Distributions have no Nix package yet, so the operator builds the daemon on the second machine from a checkout with `cabal install machine-distribution:exe:shikigami-machine` or `cabal build` and `cabal list-bin`.

Update the package documentation: in `docs/architecture/packages.md`, describe `machine-pack` (its main library on the SDK, its SDK-only `protocol` sublibrary, its `gateway` and `daemon` sublibraries, which links `shikigami-workers` and which does not) beside the Kikan binding, and `machine-distribution` beside the other distributions; in `docs/dependency-cohort.md`, add a short dated section recording that `warp-tls` and `tls-session-manager` are both new, their versions and upstream tags, and that they enter only the pack's solve, so `nix/qualification/cohort.json` (which exports the closure of the seven stock packages, `tools/qualification/export-cohort.py`; packs are not in it) does not change.


## Concrete Steps

Run every command from the repository root inside `nix develop`. Discover and verify dependencies before touching a Cabal file:

```bash
mori registry show yesodweb/wai --full
mori registry show kazu-yamamoto/crypton --full
cabal build all --dry-run
jq -r '."install-plan"[] | [."pkg-name", ."pkg-version"] | @tsv' dist-newstyle/cache/plan.json | grep -E '^(warp|warp-tls|tls|tls-session-manager|crypton|crypton-x509|websockets|wai-websockets)\b'
```

Read `Network.Wai.Handler.WarpTLS` (`runTLS`, `tlsSettings`), `Network.Wai.Handler.WebSockets` (`websocketsOr`), `Crypto.PubKey.Ed25519`, the `tls` client hooks (`onServerCertificate`) and `Network.WebSockets` (`runClientWithStream`, the connection options) on disk, and check each released version on Hackage and the upstream tag before writing a bound.

Milestone 1:

```bash
cabal build machine-pack kikan-shikigami shikigami-machine-admin
cabal test shikigami-core-test --test-options='-p "kernel boundary"' --test-show-details=direct
cabal test machine-pack-test --test-options='-p "machine vocabulary" -p "machine protocol"' --test-show-details=direct
cabal run shikigami-machine-admin -- flows
cabal run shikigami-machine-admin -- --describe-config | grep -E 'machines\.(gateway|daemon)'
cabal build exe:api-baseline exe:shikigami exe:shikigami-agent-run exe:shikigami-local shikigami-core kikan-shikigami-binding exe:shikigami-machine-admin
just api-baseline-pin cli-shikigami-machine-admin
just haskell-conventions
just domain-value-types
just kernel-fitness
just api-baseline
just keiro-gate
```

Expected: the two groups pass with a nonzero case count; `flows` prints a `machines` line under `packs:`; `--describe-config` lists both keys with their environment variables; the kernel boundary group passes, including the planted sublibrary case; `kernel-fitness` passes with the nine new `pack-sdk` entries (before the `module-ownership.json` edit it fails with `SdkExportsDrifted "pack-sdk"`); `machine-values.py` reports every probe refused; `api-baseline` reports the new provisional surface pinned and no other change.

Milestone 2:

```bash
just new-migration machine-registry
(cd shikigami-migrations/sql-migrations && shasum -a 256 0056-machine-registry.sql >> migrations.lock)   # use the allocated name
(cd shikigami-migrations && SHIKIGAMI_REGENERATE_EXPECTED_SCHEMA=1 cabal test shikigami-migrations-test)
cabal test shikigami-migrations-test
just migration-schema-isolation
cabal test machine-pack-test --test-options='-p "machine registry" -p "machine admin verbs" --num-threads 1' --test-show-details=direct
cabal run shikigami-machine-admin -- machines offer --name laptop-a --json
cabal run shikigami-machine-admin -- machines revoke laptop-a --json
just api-baseline-pin cli-shikigami-machine-admin
```

Run the PostgreSQL groups with `--num-threads 1` if connection exhaustion recurs (friction entries `docs/friction-log/2-default-postgresql-test-parallelism-exhausts-fixture-connections.md` and `docs/friction-log/5-parallel-postgresql-suite-exhausts-ephemeral-connection-capacity.md`). The `offer` line prints the code once; `revoke` on the offered machine prints `"status":"revoked"`. Rerun the five checks.

Milestone 3:

```bash
cabal build all
cabal test shikigami-core-test --test-options='-p AppConfig' --test-show-details=direct
cabal test machine-distribution-test --test-options='-p "session check"' --test-show-details=direct
cabal build exe:api-baseline exe:shikigami exe:shikigami-agent-run exe:shikigami-local shikigami-core kikan-shikigami-binding exe:shikigami-machine-admin exe:shikigami-machine
just api-baseline-pin cli-shikigami-machine
env -u PG_CONNECTION_STRING SHIKIGAMI_MACHINES_GATEWAY='{"bind":"127.0.0.1","port":8443,"certificate":"/tmp/g/gateway.crt","privateKey":"/tmp/g/gateway.key"}' \
  cabal run shikigami-machine-gateway -- --check-config ; echo "exit $?"
cabal run shikigami-machine -- --check-config ; echo "exit $?"
SHIKIGAMI_MACHINES_DAEMON='{"stateDirectory":"/tmp/m","gatewayHost":"127.0.0.1","gatewayPort":8443,"gatewayFingerprint":"00"}' ANTHROPIC_API_KEY=x \
  cabal run shikigami-machine -- --check-config ; echo "exit $?"
cabal test shikigami-core-test kikan-shikigami-test machine-pack-test machine-distribution-test
just haskell-conventions && just domain-value-types && just kernel-fitness && just api-baseline && just keiro-gate
```

Expected: the gateway's configuration check exits 4 naming `database.connection_string` (the variable was removed); the daemon's check exits 4 naming `machines.daemon` as missing; with `SHIKIGAMI_MACHINES_DAEMON` set it exits 4 naming `database.connection_string` (`PG_CONNECTION_STRING`) and `credentials.providers.anthropic.api_key` (`ANTHROPIC_API_KEY`) as forbidden, because the development shell exports the first and the line sets the second. (The fingerprint `00` is never reached: the forbidden-key refusal happens during resolution.)

A manual walk-through on one host (two terminals for gateway and daemon, one for the admin command), using the certificate from `docs/operations/machines.md` and the fingerprint it printed:

```bash
export SHIKIGAMI_MACHINES_GATEWAY='{"bind":"127.0.0.1","port":8443,"certificate":"'"$HOME"'/.config/shikigami/gateway/gateway.crt","privateKey":"'"$HOME"'/.config/shikigami/gateway/gateway.key","heartbeatSeconds":5}'
cabal run shikigami-machine-gateway

cabal run shikigami-machine-admin -- machines offer --name laptop-a --json

export SHIKIGAMI_MACHINES_DAEMON='{"stateDirectory":"'"$HOME"'/.local/state/shikigami-machine","gatewayHost":"127.0.0.1","gatewayPort":8443,"gatewayFingerprint":"<hex>"}'
machine_env() {
  env -u PG_CONNECTION_STRING -u ANTHROPIC_API_KEY -u OPENAI_API_KEY -u TYPESAFE_API_KEY \
    -u SHIKIGAMI_KAFKA_BROKER -u SHIKIGAMI_KAFKA_ACTIVITY_TOPIC -u SHIKIGAMI_KAFKA_EVENTS_TOPIC \
    -u SHIKIGAMI_KAFKA_STREAM_GROUP -u SHIKIGAMI_KAFKA_EVENTS_GROUP \
    -u SHIKIGAMI_KAFKA_INCLUDE_AGENT_ACTORS -u SHIKIGAMI_KAFKA_DEAD_LETTER_QUEUE "$@"
}
printf '%s' '<code>' | machine_env cabal run shikigami-machine -- enroll --offer <offer-id>
cabal run shikigami-machine-admin -- machines approve laptop-a --fingerprint <printed fingerprint> --operator me --json
machine_env cabal run shikigami-machine -- run
cabal run shikigami-machine-admin -- machines revoke laptop-a --json
```

Expected: `enroll` prints the fingerprint and exits 0; `approve` prints `"status":"enrolled"`; `run` logs `machine.daemon.session.opened` and answers a heartbeat every interval; after `revoke`, `run` logs `machine.daemon.session.refused` with class `revoked` within one interval and exits 10, and a second `run` exits 10 at once.

Every implementation commit follows Conventional Commits and carries the trailers `MasterPlan: docs/masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md`, `ExecPlan: docs/plans/119-enroll-machines-and-hold-outbound-daemon-sessions-with-revocable-identities.md` and `Intention: intention_01m6m0b6zxebfv3yatcy7fvbgk`.


## Validation and Acceptance

Every milestone is accepted only when `just haskell-conventions`, `just domain-value-types`, `just kernel-fitness`, `just api-baseline`, `just keiro-gate` and `cabal test` for each prior consumer it touches (`shikigami-core-test`, `kikan-shikigami-test`, and the pack and distribution suites) pass.

Milestone 1 is accepted when the pack is visible from `shikigami-machine-admin` (`flows` lists `machines`; `--describe-config` lists `machines.gateway` and `machines.daemon`), the Kikan distribution builds with `machinePack` in its pack list, `kernel-fitness`, extended in this milestone to hold every sublibrary the main library depends on to the SDK-only rule (its planted case fails as specified), confirms that the main library and `machine-pack:protocol` reach no non-SDK Shikigami component and no forbidden package, and the vocabulary and protocol groups show: every frame, envelope, operation and outcome round-trips through `encodeFrame` and `decodeFrame`; an object with an extra key, a missing key, a wrong `format` or an unknown tag is refused; a 16385-byte frame is refused `BeforeAuthentication` and a 2097153-byte frame `Authenticated`, both before parsing (a test supplies bytes that are not JSON and still gets `FrameTooLarge`); `BoundedContent` of `contentBytes + 1` bytes is refused on decode; `validReceipt` refuses a `GitObserved` whose diff exceeds `contentBytes` and accepts a `FileRead` of exactly `contentBytes`, whose encoded frame is under `frameBytes` and refuses a `ProcessObserved` whose `stdout` and `stderr` `OutputPrefix.bytes` together exceed `contentBytes`; `validCommand` refuses a `Provision` with `base = Just` and any other operation with `base = Nothing`; `LaunchInput` and `ProcessOutput` round-trip and their decoders are strict (an extra key, a missing key, a negative or non-integral number and a non-base64 `bytes` are refused); `mkLaunchInput` and the `LaunchInput` decoder refuse `seconds = 0`, `outputBytes = 0` and `outputBytes = contentBytes + 1` and accept `outputBytes = contentBytes`; an `OutputPrefix` whose `bytes` exceed `contentBytes` is refused on decode; `encodeFrame` refuses a `ReplaceFile` command whose content exceeds the bound; `operationClass` is total (compiled with `-Werror=incomplete-patterns`, plus a test that enumerates one value of each constructor); `sessionMessage` matches a fixed byte vector and changes when any of nonce, subject or fingerprint changes; a signature over a machine subject does not verify for an offer subject with the same text; `CommandOrigin` round-trips both constructors and refuses an object mixing their fields; `MachineId` refuses a UUIDv4 payload, a foreign prefix and a noncanonical encoding; `MachineName` refuses uppercase, 65 characters and a leading hyphen; `parseMachinePublicKey` refuses 31 and 33 bytes; and a test that enumerates every constructor checks that no two constructors in `MachinePack.Types` and `MachinePack.Protocol` render the same JSON tag within one type. `machine-values.py` proves the opaque values cannot be forged.

Milestone 2 is accepted when the registry group shows: offer, claim, approve and revoke in order, with the row's status at each step; `NameTaken` for a second offer of one name; a repeated claim with the same digest and key returning the same record, a different key returning `OfferAlreadyClaimed`, a wrong code `CodeMismatch` and an expired offer `OfferExpired`, none of them changing a row; two concurrent claims of one offer producing one winner; `approveMachineTx` with a wrong fingerprint returning `FingerprintMismatch` and on a revoked machine `MachineIsRevoked`; `recordSessionOpenedTx` returning `SessionKeyUnknown` for an unknown id and for a known id with another key, `SessionAwaiting` before approval and `SessionOfRevokedMachine` after revocation, each with no row change; a second open for the same machine closing the first with `superseded` and leaving exactly one open row; two concurrent opens for one machine leaving exactly one open row; `revokeMachineTx` closing the open session with `revoked`; a row with a malformed `containment` value or a fingerprint that does not match its key yielding `MachineCorrupt` and no mutation; and a page of at most 64 rows. The admin group shows that `offer` prints the code exactly once and stores only its digest (the code string does not appear in any table).

Milestone 3 is accepted when the two-process session check shows, in order: an offer; `shikigami-machine enroll` in its own process producing an `AwaitingApproval` row with the printed fingerprint and exiting 0; approval; `shikigami-machine run` in its own process receiving `Welcome` with an empty `fences` list and the configured `heartbeatSeconds`, with one open session row; two heartbeats; revocation, after which the gateway closes the socket with `SessionRevoked` within one heartbeat interval, the daemon exits 10, the session row is closed with `revoked` and the machine is `Revoked`; and a new `run` refused with `SessionRevoked` at once, exiting 10 without backoff. The same group also shows these refusals against the gateway process: a `Proof` signed by a different key than the one in `Hello` answers `NotAccepted` and leaves the registry unchanged; the same `Proof` bytes replayed on a new connection answer `NotAccepted`; a valid proof by a fresh key claiming the revoked machine's id answers `SessionUnknownKey`, not `SessionRevoked`; an enrolling proof with a wrong code answers `NotAccepted` and leaves the offer unclaimed; a 16385-byte first frame closes the connection with no registry change; a second `run` with the same identity supersedes the first, which receives `SessionSuperseded` within one interval, leaving one open row; with `maxSessions` 1, a second enrolled machine is answered `NotAccepted`; the daemon's `--check-config` exits 4 naming the forbidden key when `PG_CONNECTION_STRING`, `SHIKIGAMI_KAFKA_BROKER` or `ANTHROPIC_API_KEY` is set (one case each), and `run` refuses to start the same way; `endSession` closes the open session, the gateway records the close, and the daemon reconnects with a fresh `Hello` and a new session row; the gateway's `--check-config` without `machines.gateway` exits 4 naming it; and the captured standard error of both processes contains neither the enrollment code, the nonce, the signature, the key bytes nor the certificate. `docs/operations/machines.md` exists and its `openssl` commands produce a certificate the gateway serves and a fingerprint the daemon accepts (the implementer runs them once by hand).


## Idempotence and Recovery

The migration uses `IF NOT EXISTS` and creates no backfill; once applied it is only rolled forward. If `just new-migration` was run twice by mistake, delete the extra file and its manifest line before anything else lands. `offerEnrollmentTx` refuses an existing name rather than reissuing a code: revoke the old machine and offer a new name. `claimEnrollmentTx` converges for the same key, so a daemon that crashed after its proof can rerun `enroll` with the same state directory. `enroll` refuses to overwrite an existing key; to re-enroll, delete the state directory deliberately and revoke the old machine centrally. A session row left open by a crashed gateway stays open until the machine's next session supersedes it; plan 123 decides how inspection presents such a row. Revocation is terminal and idempotent. If a milestone's check fails halfway, the pack and distribution changes are additive and can be reverted file by file; the pack-SDK and `module-ownership.json` edits must be reverted together, or `just kernel-fitness` fails with `SdkExportsDrifted`.


## Interfaces and Dependencies

This plan owns `MachinePack` (`machinePack`), `MachinePack.Types`, `MachinePack.Bounds`, `MachinePack.Protocol` (in `machine-pack:protocol`), `MachinePack.Setting`, `MachinePack.Store` (registry functions), `MachinePack.Admin` (`machines offer|approve|revoke`), `MachinePack.Gateway` (`machineGatewayRoleInfo`, `runGateway`, `GatewayHooks`, `noGatewayHooks`), `MachinePack.Client` (`MachineSessionHandler`, `MachineClient`, `SessionStop`, `ClientSettings`, `newMachineClient`, `endSession`, `refusingHandler`, and the one-connection layer `GatewayTarget`, `withGatewayConnection`, `sendFrame`, `receiveFrame`, `authenticate`, `enrollMachine`), `MachinePack.Identity` and `MachinePack.Daemon` (`machineDaemonRoleInfo`), in the packages `machine-pack` (main library and the `protocol`, `gateway` and `daemon` sublibraries) and `machine-distribution` (`shikigami-machine-admin`, `shikigami-machine-gateway`, `shikigami-machine`). Plan 120 adds `MachinePack.Policy` and `MachinePack.Ledger`, plan 121 `MachinePack.Host` (both in `daemon`), and plan 122 `MachinePack.Relay` (in `gateway`) and the `shikigami-machine-agent-run` and `shikigami-machine-worker` executables. This plan declares `LaunchInput`, `mkLaunchInput`, `ProcessOutput` and `OutputPrefix` as plan 121 specifies them; plan 121 owns their meaning and the bounding helpers. Plan 120's reload calls `endSession`. `sessionIsOpenTx` is a Store function beyond the contract's list. Plan 120 consumes `CommandEnvelope`, `MachineOperation`, `OperationClass`, `MachineRefusal`, `MachineCommandId`, `FenceEnvelope`, `PolicyRevision`, `MachineFacts`, `MachinePack.Bounds`, `MachinePack.Identity` and `MachineSessionHandler`. Plan 121 implements the handler (including `onSessionOpened`) and calls `sendReceipt`. Plan 122 adds command and fence tables and functions to `MachinePack.Store`, fills `GatewayHooks`, adds the site registration to `machinePack` and adds its own pack-SDK re-exports. Plan 123 adds `machines list|inspect` and metrics. Widening `MachineRefusal`, `MachineOperation`, `MachineOutcome` or `SessionRefusal` is a MasterPlan Integration Points change made there first.

Kernel changes this plan makes: two `Role` constructors, two key declarations, the pack-key case in `missingRequirements`, `roleForbidsKey`, `roleForbiddenEnvironment` and the refusal in `appConfigRunWith`, the `SdkSublibraryEscapesSdk` rule in `KernelBoundarySpec` (test only), and nine `pack-sdk` re-exports (the contract's seven plus `Shikigami.Trust.LocalOperator.Approvals` and `Shikigami.Workspace.Instructions`) with their `kernel.sdkModules` entries. The kernel gains no namespace and no module. Shared files edited, which the MasterPlan asks children to serialize: `shikigami-core/src/Shikigami/App/Config.hs`, `shikigami-core/shikigami-core.cabal` (`pack-sdk`), `tools/style/module-ownership.json`, `cabal.project`, `packs/kikan-shikigami/src-shared/Packs.hs`, `packs/kikan-shikigami/kikan-shikigami.cabal`, `packs/machine-distribution/machine-distribution.cabal`, `api-baseline/surfaces.dhall` and its CLI goldens, `shikigami-core/test/Shikigami/KernelBoundarySpec.hs`, `docs/architecture/api-baseline.md`, the migration manifest and lock, `shikigami-migrations/expected-schema.txt`, `justfile` (`domain-value-types` and the `api-baseline` build comment), and `docs/architecture/packages.md`.

Third-party dependencies: `crypton` (Ed25519, SHA-256, random bytes), `mmzk-typeid`, `tls`, `crypton-x509`, `network`, `websockets`, `warp`, `wai`, `wai-websockets` and the new `warp-tls` with its new dependency `tls-session-manager`. This plan writes no version from memory; each bound is verified as Concrete Steps describes. Packs are not in `nix/qualification/cohort.json`, so the pack's dependencies (including the new `warp-tls` and `tls-session-manager`) do not enter it, and no stock package gains a dependency.


## Revision Notes

2026-12-01: Rewrote the plan to match the reconciled MasterPlan contract, ADR 0135 and ADR 0136. The machine concept moves from `Shikigami.Machine` in core, workers and server into the pack `machine-pack` and the distribution `machine-distribution`; the names and the library split follow the rules `just kernel-fitness` enforces, which the contract's `packs/shikigami-machines` would break. The protocol fixes the 2026-11-30 review findings (distinct refusal constructors, consistent bounds in `MachinePack.Bounds`, a domain-separated signed message, no registry change before a valid proof, one session per machine, a non-blocking handler with a receipt queue, the full refusal set, a `PolicyRevision` newtype and `NoProcessProfile`). The kernel's role, required-key and forbidden-key changes and seven pack-SDK re-exports are stated exactly. The session check runs between two real processes, two initiative ADRs are scheduled in Milestones 1 and 3, and an operations document with certificate instructions is added. The stale remark about MasterPlans 19 and 20 is removed.

2026-12-01 (second pass): Aligned with the MasterPlan's revised Integration Points. `machinesPack` became `machinePack`; `Types`, `Protocol` and `Bounds` moved to the SDK-only `machine-pack:protocol` sublibrary; `shikigami-machine-admin` joined `machine-distribution` with a provisional `CliHelp` surface (and one for `shikigami-machine`), and the examples distribution is no longer changed. `CommandBinding` gained `base :: Maybe` and `origin :: CommandOrigin`; `Provision`, `LaunchProcess`, `Integrate`, `Provisioned` and `ProcessObserved` take the contract's shapes, with `LaunchInput` and `ProcessOutput` declared as plan 121 specifies them; the per-receipt content total, `onSessionOpened`, and the identity/ledger split follow the contract. Two pack-SDK re-exports beyond the contract's seven (`RuleName`, `InstructionBundle`) are recorded as required by the contract's own shapes.

2026-12-01 (review fixes): The daemon now refuses `database.connection_string`, `kafka.*` and `credentials.providers.*`, with `roleForbiddenEnvironment` naming the eleven mapped variables that the session check, walk-through and operations document unset. Removed the contradictory placeholder statements about `LaunchInput` and `ProcessOutput`; Milestone 1 tests their strict codecs and `mkLaunchInput` bounds. Milestone 1 extends `KernelBoundarySpec` so sublibraries the main library depends on are SDK-only, which makes the `protocol` acceptance claim checkable. Added `endSession`, and the two new `CliHelp` executables join the `api-baseline` build list.
