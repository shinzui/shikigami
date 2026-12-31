---
id: 179
slug: move-danwa-and-the-kafka-intake-out-of-the-kikan-binding
title: "Move Danwa and the Kafka intake out of the Kikan binding"
kind: exec-plan
created_at: 2026-12-30T17:05:51Z
intention: "intention_01mb3y4ymheeva8fwnq3r6k1fc"
master_plan: "docs/masterplans/32-let-agents-hold-peer-conversations-through-danwa-without-kikan.md"
provenance:
  created_by:
    model: "claude-opus-5-6"
    harness: "claude-code"
    at: 2026-12-30T17:05:51Z
  reviews:
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-31T01:13:03Z
      verdict: "changes-requested"
      note: "Names the wrong baseline surface for the new kernel export and leaves the pack's public surfaces unregistered; applied in the same day's update"
  revisions:
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-31T01:13:03Z
      mode: "update"
      note: "Pin kernel-ports, register the Danwa pack's output surfaces, name the cohort exporter, restate why the client pin stays"
    - model: "claude-opus-5-6"
      harness: "claude-code"
      at: 2026-12-31T01:25:53Z
      mode: "implement"
      note: "Implement the Danwa pack, the Kafka intake and their boundary"
---

# Move Danwa and the Kafka intake out of the Kikan binding

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

After this change, Shikigami's support for Danwa and for reading events from Kafka lives in
two packages that contain no Kikan code. Danwa is the conversation service in
`mori://shinzui/danwa`. Someone building a distribution can include Danwa alone, and the Kikan
distribution includes the same package.

Nothing changes for an existing Kikan deployment. Commands, setting keys, environment
variables, output kinds, declarations and authorization stay the same. You can see the result
in `kikan-shikigami admin flows`, which lists a `danwa` pack beside `kikan-binding`, and in a
boundary test that fails if either new package gains a Kikan dependency.


## Progress

- [x] M1. `packs/danwa-pack` provides Danwa's output, conversation channel, approval channel and settings, and the Kikan distribution composes it. (2026-12-30) The moved cases pass in `danwa-pack-test` (15), with the binding's 77, the distribution's 49, the watchdog's 115 and the initiative's 120. In `kikan-shikigami admin flows` only the Danwa contributions moved, from `kikan-binding` to `danwa`.
- [x] M2. `packs/kafka-intake` provides both Kafka consumer roles, and the Kikan binding no longer has an `intake` library. (2026-12-30) The nine moved cases pass in `kafka-intake-test`, and `--help` and `--describe-config` of both Kikan consumers are byte for byte what they were.
- [x] M3. The boundary rules, Nix cohort, API baseline, guides and a new ADR describe the split, and all Kikan suites pass. (2026-12-30) `just api-baseline` has no finding, the Kikan suites pass, and `build-apple.sh packages.aarch64-linux.kikan-shikigami-worker` passes at `f073ffd7`.


## Surprises & Discoveries

A review on 2026-12-30 found these by reading the source, before any work started.

- `Shikigami.Approval.Channel` belongs to the baseline surface `kernel-ports`
  (`api-baseline/surfaces.dhall`). This plan first said that `renderApprovalMessage` would
  appear in `pack-service-ports`, which holds the conversation channel and tracker provider.
- The baseline pins `packs/kikan-shikigami-binding/dhall/Outputs.dhall` by its semantic
  hash (`semanticHash` in `tools/api-baseline/src/ApiBaseline/Run.hs`). Replacing a
  definition with an import of an equal expression leaves that hash unchanged.
- Danwa moved to Keiro 0.29 on 2026-12-30, so the old client pin is no longer forced. The
  newer client types every id, which is a change of types and belongs to plan 180.

Found while implementing M1:

- The baseline was not green. At default parallelism the shared PostgreSQL fixture ran out of
  connections, a limit the friction log already records (FRIC-145, FRIC-148). With
  `TASTY_NUM_THREADS=8` one case still failed before any change: `IR-19 case 2` in
  `WatchdogQualificationSpec`. Plans 171 and 172 had tightened two rules it relied on. Child
  admission now needs a parent that has journaled a step, and a bound approval deadline now
  checks the wall clock. The test was repaired; no product code changed for it.
- The watchdog fixtures deliver to a Danwa output but took their registry from the binding
  alone, so three cases lost their delivery. The distribution's tests now build one registry
  from both packs in `Kikan.Fixture.Outputs`.

Found while implementing M3:

- `just haskell-conventions` already failed, in files this plan does not touch. None of its
  findings is in a file changed here.
- The only configured remote builder is x86_64, so the aarch64 Nix build uses the disposable
  Apple container in `tests/workspace/build-apple.sh`.


## Decision Log

- Decision: Change no behavior in this plan, including Danwa behavior known to be wrong.
  Rationale: The proof that the move is safe is that every existing test passes with only its
  imports changed. [Plan 180](180-run-a-danwa-agent-without-kikan.md) fixes who authors a reply.
  Date: 2026-12-30
- Decision: Move both consumer roles, not only the event consumer.
  Rationale: They share one Kafka transport, and neither uses a Kikan service. Splitting them
  would make the binding depend on the new package for transport or keep a copy.
  Date: 2026-12-30
- Decision: Keep the binding's typed Danwa exports as re-exports.
  Rationale: `flow-pack-watchdog` and existing Dhall declarations import them from the
  binding, and the baseline surface `kikan-output-helpers` pins them.
  Date: 2026-12-30
- Decision: Leave the Danwa client pin where it is.
  Rationale: Current Danwa would build here, but its client types every id, so adopting it
  means editing the adapter and its tests. This plan's proof is that only imports change.
  [Plan 180](180-run-a-danwa-agent-without-kikan.md) raises the pin with the author fix.
  Date: 2026-12-30
- Decision: Register the Danwa pack's two public output surfaces in the API baseline.
  Rationale: ADR-133 has the plan that ships a surface register it in report mode. After
  this plan a standalone user imports `DanwaPack.Outputs` and the pack's Dhall helpers
  directly, and nothing else would pin them.
  Date: 2026-12-30


## Outcomes & Retrospective

Complete on 2026-12-30. Danwa's integration is `packs/danwa-pack` and the Kafka consumers are
`packs/kafka-intake`; neither names Kikan, and a boundary test keeps it so. Nothing a Kikan
operator sees changed except the pack a contribution is listed under.
[ADR-156](../adr/0156-danwa-and-the-kafka-intake-are-packages-of-their-own-beside-the-kikan-binding.md) records the split.

The boundary test had read only the `build-depends` written inside a component, so a
dependency declared in a shared stanza passed unseen. It now reads both.


## Context and Orientation

Shikigami runs declared agents. The seven `shikigami-*` packages are the *kernel*, which
names no outside service. A *pack* is a package under `packs/` that adds capabilities through
one `FlowPack` value. A *distribution* is a package of executables that passes a list of packs
to the kernel's entry points. `packs/machine-pack` and `packs/machine-distribution` are the
example to follow.

The Kikan distribution is `packs/kikan-shikigami`, and its pack list is in
`src-shared/Packs.hs`. Today `packs/kikan-shikigami-binding` holds every service adapter,
Danwa included. All paths below are inside that package:

- `src/Kikan/Shikigami/Binding/Output/Danwa.hs` is the HTTP client code.
- `src/Kikan/Shikigami/Binding/Output.hs` has `danwaConversationAdapter` and `danwaFailure`,
  and loads every service together through `KikanServices` and `loadKikanServices`.
- `src/Kikan/Shikigami/Binding/Output/Config.hs` and `Output/Http.hs` hold `DanwaConfig` and
  the Danwa HTTP client beside those of other services.
- `src/Kikan/Shikigami/Binding/Settings.hs` declares `sinks.danwa.base_url`,
  `sinks.danwa.agent_participant` and `credentials.sinks.danwa.token`.
- `src/Kikan/Shikigami/Binding/Conversation.hs` has `danwaChannel`, which turns Danwa's event
  into a conversation turn.
- `src/Kikan/Shikigami/Binding/Approval.hs` has the Danwa and Kizashi approval channels and
  `renderApprovalMessage`, which both use. Danwa is the preferred channel.
- `outputs/Kikan/Shikigami/Binding/Outputs.hs` is a public library of typed output
  configurations, with `DanwaConversationOutput`, `DanwaTarget`, `inThread`,
  `danwaConversationKind` and `danwaApprovalChannel`. `dhall/Outputs.dhall` is its Dhall form.
- `intake/Kikan/Shikigami/Binding/Intake.hs` and `Intake/Role.hs` are the Kafka transport and
  the two consumer roles. Neither uses another binding module outside `intake/`.
- `src/Kikan/Shikigami/Binding/Authority.hs` maps `danwa.conversation` to Kikan-En's action.
  Kikan-En is Kikan's authorization service. This mapping stays in the binding.

The boundary test is `shikigami-core/test/Shikigami/KernelBoundarySpec.hs`. A pack's main
library, and any of its own libraries it reaches, may use only `shikigami-core:flow-sdk` and
`shikigami-core:pack-sdk` from the kernel. A pack needs a test suite, holds no executable, and
does not take the `shikigami-` prefix.

Relevant decisions:

- [ADR-131](../adr/0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md)
  put Danwa in the Kikan binding. This plan amends that part. Service code still stays out of
  the kernel, and only consumer executables link Kafka.
- [ADR-133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
  pins public surfaces in `api-baseline/surfaces.dhall`. `kernel-ports`, which holds
  `Shikigami.Approval.Channel`, is stable, so it may only gain exports. The plan that ships
  a new public surface registers it there in report mode, in the same commit.
- [ADR-39](../adr/0039-deployment-roles-share-a-frozen-cabal-source-closure.md) builds Nix
  packages from the frozen list in `nix/qualification/cohort.json`.


## Plan of Work


### Milestone 1: the Danwa pack

At the end of this milestone, `danwaPack` provides everything Danwa, and the Kikan
distribution behaves as before with it in the pack list.

Create `packs/danwa-pack` and add it to `cabal.project`. It has a main library, a public
`outputs` library for flow code, a public `test-support` library and the suite
`danwa-pack-test`. Move each Danwa part listed above into the modules in Interfaces. Build the
Danwa client and configuration from Danwa's own settings. Keep the text of every setting and
error message.

`renderApprovalMessage` has nothing to do with either service. Move it to
`shikigami-core/src/Shikigami/Approval/Channel.hs` and re-export it from the binding's
`Approval` module, because `flow-pack-initiative`'s test support imports it from there.

In the binding, remove the Danwa fields from `KikanServices`, `KikanHttp` and
`ServiceEndpoints`, remove Danwa's registrations from `kikanBinding`, and drop `danwa-api` and
`danwa-client`. Make `Kikan.Shikigami.Binding.Outputs` re-export the moved names from
`danwa-pack:outputs`, and keep `kikanOutputKinds` and `outputConfigErrors` covering all five
kinds. In `dhall/Outputs.dhall`, define `danwaConversation` by importing
`packs/danwa-pack/dhall/Outputs.dhall`.

Add `danwaPack` to `packs/kikan-shikigami/src-shared/Packs.hs`. Move the Danwa cases of
`ConversationSpec.hs`, `OutputDispatchSpec.hs`, `ApprovalNotificationSpec.hs` and
`TypedClientSpec.hs` to the new suite. Change their imports and not their expectations. Tests
that need both packs stay in `packs/kikan-shikigami/test`.


### Milestone 2: the Kafka intake

At the end of this milestone, any distribution can build a consumer executable without the
Kikan binding.

Create `packs/kafka-intake` with one public named library, `consumer`, and the suite
`kafka-intake-test`. It has no main library, because a pack's main library may not use
`shikigami-workers` and the consumer roles must. Move `Intake.hs` and `Intake/Role.hs` there
with the consumer tests in `IntakeSpec.hs`.

The roles have `kikan-shikigami-consume-stream`, `kikan-shikigami-consume-events` and their
telemetry service names written into them. Take these from the caller through `ConsumerName`,
and pass the current values from the two Kikan executables. Log event names do not change.
Delete the binding's `intake` library.


### Milestone 3: rules, packaging and documentation

At the end of this milestone, the split is enforced and documented.

Extend `KernelBoundarySpec.hs` with one rule: `danwa-pack` and `kafka-intake`, in every
library and test suite, depend on no `kikan-*`, `shomei-*` or `rei-*` package and import no
`Kikan.` module. Test the rule on a made-up violation as well as the real tree. Correct the
message that tells authors to put every service client in the Kikan binding.

Add `danwa-pack` to `nix/qualification/cohort.json` with the libraries the binding and
`kikan-shikigami` now need. The cohort already includes both of those, so their Nix build
fails without it. Add `kafka-intake` only if a cohort component links it. The file is
written by `tools/qualification/export-cohort.py`, which records a package inside this
repository by its path; `tools/qualification/README.md` gives the command. Regenerate the
file with it, or add the entry by hand in the form the exporter writes for
`flow-pack-watchdog`.

Register two surfaces in `api-baseline/surfaces.dhall`, both provisional and in report
mode, beside the two Kikan ones they mirror: `danwa-output-helpers` checks the export list
of `DanwaPack.Outputs` in `danwa-pack:outputs`, and `danwa-output-dhall` checks
`packs/danwa-pack/dhall/Outputs.dhall` against one declaration in a new
`api-baseline/corpus/danwa/`. Copy the shape of
`kikan-output-helpers` and `kikan-output-dhall`, and read `api-baseline/Surface.dhall` for
the enforcement values.

Update `docs/architecture/packages.md`, `docs/user/sinks.md`, `docs/operations/configuration.md`
and `docs/capabilities/addressed-conversations.md` where they say the binding owns Danwa.
Write an ADR with the next free number in `docs/adr/` that amends ADR-131, and add a pointer
to it in ADR-131's status line.


## Concrete Steps

Run from the repository root inside `nix develop`. Record a baseline before changing anything:

```bash
git submodule update --init
cabal build all
cabal test kikan-shikigami-binding-test kikan-shikigami-test flow-pack-watchdog flow-pack-initiative
just api-baseline
cabal run -v0 kikan-shikigami:exe:kikan-shikigami -- admin flows > /tmp/flows-before.txt
```

After each milestone:

```bash
cabal build all
cabal test danwa-pack kafka-intake kikan-shikigami-binding-test kikan-shikigami-test
cabal test flow-pack-watchdog flow-pack-initiative
just kernel-fitness
just api-baseline
```

`just api-baseline` reports the new `renderApprovalMessage` export in the surface
`kernel-ports`. Review it, then run `just api-baseline-pin kernel-ports`. It must report no
change for `kikan-output-helpers` or `kikan-output-dhall`. The second is pinned by a
semantic hash, so the import that M1 puts in the binding's Dhall file does not change it.
After M3, pin the two new Danwa surfaces the same way.

At the end:

```bash
just haskell-conventions
just user-docs-validate
just capabilities-validate
nix build .#packages.aarch64-linux.kikan-shikigami-worker
```

If no Linux builder is configured for that last command, use
`bash tests/workspace/build-apple.sh packages.aarch64-linux.kikan-shikigami-worker`.


## Validation and Acceptance

M1 is accepted when the moved tests pass with only import and fixture-name changes,
`agents/danwa-heartbeat.dhall` and the declarations in `api-baseline/corpus/kikan/` load
without edits, and `kikan-shikigami admin flows` differs from the saved output only by the new
`danwa` pack and what moved to it. With no `approval.channel` set, Kikan still picks `danwa`.

M2 is accepted when `kikan-shikigami-consume-events --help` and
`kikan-shikigami-consume-stream --help` print the same text as before, the moved consumer
tests pass, and `packs/kikan-shikigami-binding/kikan-shikigami-binding.cabal` names no Kafka
library.

M3 is accepted when adding `kikan-en-client` to `danwa-pack` makes `just kernel-fitness` fail
with a message naming that dependency, and removing it makes the check pass. `just
api-baseline` lists `danwa-output-helpers` and `danwa-output-dhall` with no finding. The Nix
build and documentation checks above pass.

No live Danwa server is needed. This plan does not show that current Danwa accepts replies.


## Idempotence and Recovery

There is no migration, stored data or workflow change, so any commit can be reverted alone.
Commit each milestone only when `cabal build all` passes. Move files with `git mv` to keep
their history.


## Interfaces and Dependencies

This plan depends on no other plan and adds no outside library. Keep the Danwa source pin in
`cabal.project` as it is. The newer client would build, but it changes the adapter's types,
and [plan 180](180-run-a-danwa-agent-without-kikan.md) owns that change.

`packs/danwa-pack` exposes:

```haskell
module DanwaPack (danwaPack, danwaPackName)          -- FlowPack named "danwa"
module DanwaPack.Settings (danwaSettings, DanwaEndpoint (..), loadDanwaEndpoint)
module DanwaPack.Output (danwaOutputRegistrations, danwaConversationAdapter)
module DanwaPack.Output.Client                       -- from Binding.Output.Danwa
module DanwaPack.Conversation (danwaChannel)
module DanwaPack.Approval (danwaApprovalChannels, danwaAsk)

-- the public library danwa-pack:outputs, which uses flow-sdk only
module DanwaPack.Outputs
  ( danwaConversationKind, danwaApprovalChannel,
    DanwaConversationOutput (..), DanwaTarget (..),
    danwaConversationOutput, danwaOutputErrors, inThread )
```

`packs/kafka-intake` exposes, from its `consumer` library:

```haskell
module KafkaIntake           -- from Binding.Intake
module KafkaIntake.Role

data ConsumerName = ConsumerName
  { binary :: !Text,           -- "kikan-shikigami-consume-events"
    telemetryService :: !Text  -- "kikan-shikigami.consume-events"
  }

consumeEventsRoleInfo, consumeStreamRoleInfo :: ConsumerName -> [FlowPack] -> RoleInfo
```

The kernel gains one export in `Shikigami.Approval.Channel`:

```haskell
renderApprovalMessage :: ReviewRequestId -> AwakeableId -> Duration "approval" -> ApprovalRequest -> Text
```

Commits follow Conventional Commits and end with:

```text
MasterPlan: docs/masterplans/32-let-agents-hold-peer-conversations-through-danwa-without-kikan.md
ExecPlan: docs/plans/179-move-danwa-and-the-kafka-intake-out-of-the-kikan-binding.md
Intention: intention_01mb3y4ymheeva8fwnq3r6k1fc
```


Revision, 2026-12-30: reviewed against the source before implementation. The new kernel
export is pinned in `kernel-ports`, not `pack-service-ports`. M3 registers the Danwa pack's
two output surfaces in the API baseline and names the tool that writes the Nix cohort. The
Danwa client pin stays here for a new reason, and plan 180 raises it.
