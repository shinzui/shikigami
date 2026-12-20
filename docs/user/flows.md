---
type: "Guide"
title: "Flows"
description: "Implement durable Flow behaviors in a flow pack, compose them into an executable, and inspect them."
docId: "DOC-6"
tags: ["flows", "workflows"]
generated:
  by: process:shikigami-user-docs-okf-migration
  at: 2026-12-19T12:00:00Z
---

# Flows

A procedure of coding agents, declared tools and approvals is usually better written as a
[playbook](playbooks.md) in Dhall; write a Haskell flow for behavior a playbook cannot express.

`Flow` is the Haskell behavior DSL for agents whose work is a durable process, not a
single synchronous computation. It is an embedded DSL: flows are ordinary Haskell functions
using typed combinators, not a new Dhall syntax or a separate `.flow` language.

Dhall still declares the agent:

```dhall
behavior = Schema.Behavior.Flow { name = "at-risk-customer" }
```

The string names a compiled Haskell flow that the executable was composed with. A flow
ships in a *flow pack*, a library outside `shikigami-core`; see [Flow packs](#flow-packs).
The Dhall file owns identity, trigger shape, and any ordinary post-run sinks. The Haskell flow owns
control flow: journaled steps, waits, mid-run sink emissions, memory writes, and timeout or
acknowledgement branches.

## When to use Flow instead of Dhall

Stay with the simpler behavior arms when the agent can run once and return one JSON value:

| Need | Use |
| --- | --- |
| A cheap rule over structured fields | A registered `ShikumiProgram` |
| A typed pipeline or model-backed classifier | `ShikumiProgram` |
| Natural-language instructions and tools | `Skill` |

Use `Flow` when the behavior needs a lifecycle:

| Need | Why Flow |
| --- | --- |
| Wait for a human answer | Flow can park the keiro workflow and resume later. |
| Escalate after a deadline | Flow can combine an acknowledgement wait with a durable timeout. |
| Emit a sink before the run is complete | Flow can enqueue replay-safe sink intents mid-run. |
| Avoid repeating work after a crash | Flow journals named steps and replays recorded results. |
| Show or validate the lifecycle | Flow carries a keiki-rendered Mermaid state diagram. |
| Branch on a typed model result | The Decision capability pins admitted program/model state and replays validated results. |

Do not use Flow just to choose a recipient, tweak a prompt, or add a sink. Those are Dhall
declaration concerns. Flow is for behavior that has state over time.

## The DSL shape

A flow is an `effectful` Haskell function under `FlowEffects`:

```haskell
myFlow :: FlowEffects es => Value -> Eff es Value
myFlow payload = do
  activity <- currentActivity
  prior <- recall "history" (MemoryQuery "relevant prior memory")
  verdict <- step (StepName "classify") (pure (classify payload activity prior))
  if isLowRisk verdict
    then pure (toJSON verdict)
    else do
      _ <- emitSignal "alert" (alertFor verdict) (toJSON verdict)
      _ <- remember "alert-note" (toJSON ("alert emitted" :: Text))
      pure (toJSON verdict)
```

`FlowEffects` is the kernel's capability row. It includes `Workflow`, `Memory`, `Sink`,
`Activity`, `Acknowledgement`, `Delegate`, `Routing` and `Decision`. It exposes neither
`IOE` nor `Store`: external effects go through capability interpreters, which own their
journal and authorization boundaries. A named `step` in a flow body can checkpoint a pure
result.

Memory and sink calls take explicit stable labels. Their resulting journal names are
durable identifiers, and a pack owns the ones its flows journal: every label starts with
the pack's name, and the pack pins them in a golden file. Follow
[Workflow versioning](../workflow-versioning.md) before changing one.

## Flow packs

A flow pack is an ordinary Cabal library package that exports one `FlowPack` value. It
depends on two small public components of `shikigami-core` and on no other Shikigami
component:

| Component | Module | Who may import it |
| --- | --- | --- |
| `shikigami-core:flow-sdk` | `Shikigami.Flow.Sdk`, `Shikigami.Flow.Sdk.Program` | A flow body and the pack value |
| `shikigami-core:pack-sdk` | `Shikigami.Pack.Sdk` | A pack's interpreter only |

You never edit `shikigami-core` to add a flow: a new flow goes in a pack's `flows`, not in
a kernel registry. `just kernel-fitness` fails the build if a use case is added to the core,
and its message points back to this section. Only a genuine kernel primitive joins the
builtin pack (`Shikigami.Flow.Builtin`), and that needs an ADR; today it holds
`run-declared-tool` and `adaptive-delivery`.

This repository has four packs: `packs/flow-pack-examples` (the teaching flows
`at-risk-customer`, `objective-example`, `shikumi-decision-example`,
`shikumi-judgment-example`, `delegation-proof` and `repository-review`), `packs/flow-pack-practice-review`,
`packs/flow-pack-initiative` and `packs/flow-pack-watchdog`. The walk-through below follows
`at-risk-customer`. Its layout is the layout of every pack:

```text
packs/flow-pack-examples/
  flow-pack-examples.cabal
  bodies/FlowPack/Examples/Body/AtRiskCustomer.hs    the flow body
  src/FlowPack/Examples.hs                           examplesPack :: FlowPack
  src/FlowPack/Examples/Lifecycle/AtRiskCustomer.hs  the keiki lifecycle
  agents/at-risk-customer-flow.dhall                 the agent that names the flow
  test/Main.hs  test/golden/labels.txt               tests and the label inventory
```

Three rules shape it, and the fitness check enforces each:

- **Bodies are a separate sublibrary.** `library bodies` depends on
  `shikigami-core:flow-sdk` alone. GHC exposes only the modules of components a library
  depends on, so a body cannot import `IOE` or the store. Adding `import Effectful (IOE)`
  to a body fails the build with "member of the hidden package".
- **The pack library depends on the SDK only.** It may add `shikigami-core:pack-sdk`, which
  is where an interpreter finds `IOE`, `Store` and the run's read view. It holds no
  executable.
- **Packs and distributions are not named `shikigami-*`.** A pack is `flow-pack-<name>`
  with modules under `FlowPack.<Name>`.

### The pack value

A body that needs kernel capabilities alone is wrapped with `kernelCapabilityFlow`:

```haskell
module FlowPack.Examples (examplesPack) where

import FlowPack.Examples.Body.AtRiskCustomer (atRiskCustomerFlow, atRiskCustomerFlowName)
import FlowPack.Examples.Lifecycle.AtRiskCustomer (atRiskCustomerMermaid)
import Shikigami.Flow.Sdk

examplesPack :: FlowPack
examplesPack =
  FlowPack
    { name = either (error . show) id (parseFlowPackName "examples"),
      flows = [kernelCapabilityFlow atRiskCustomerDefinition atRiskCustomerFlow],
      decisionPrograms = [],
      retainedCodecs = [],
      tasks = [],
      settings = [],
      triggers = noTriggerHooks,
      adminVerbs = [],
      gauges = [],
      authorities = [],
      outputs = [],
      approvalChannels = [],
      trackerProviders = [],
      conversationChannels = []
    }

atRiskCustomerDefinition :: FlowDef
atRiskCustomerDefinition =
  FlowDef
    { name = atRiskCustomerFlowName,
      lifecycle = LifecycleDiagram {mermaid = atRiskCustomerMermaid, validationWarnings = []},
      decisionSlots = [],
      requiresDefaultModel = DefaultModelRequired,
      decisionMode = StrictDecisions
    }
```

The original v1 constructor contributes no workspace sites or live directory sources.
If you copied an example with `workspaceSites = []` or `directorySources = []`,
delete those empty fields. For a pack that provides either service, use
`FlowPackWithServices` with the same fourteen fields above and one more field.
For example, a pack that provides both can set
`services = [WorkspaceSiteService site, DirectoryService source]`.
To migrate lists, use
`services = map WorkspaceSiteService sites <> map DirectoryService sources`.

Use `pack.workspaceSites` and `pack.directorySources` to read either kind of
pack. Both return empty lists for ordinary packs. Match both constructors if
you destructure a pack. Only `FlowPackWithServices` has a `services` field.

Every `FlowDef` declares its decision slots, whether it needs the process's default model,
and its decision mode. `StrictDecisions` holds a declaration to every slot. An
`AdvisoryDecisions` flow treats a decision as an optional opinion: a slot whose models the
declaration does not list is left out, and a decision that cannot be made is reported to
the body instead of failing the run. See [Typed decisions in Flows](typed-decisions.md)
and the [registration guide](../shikumi-flow-decisions.md) for programs, retained codecs
and labels.

### A pack with a capability of its own

A flow that needs something the kernel does not provide defines its own capability. The
effect and its operations live in `bodies`, and the body is typed
`(FlowEffects es, Mine :> es) => Value -> Eff es Value`. The interpreter lives in the pack
library and is the only place the pack may perform IO:

```haskell
myFlow :: MyRuntime -> PackFlow
myFlow runtime =
  PackFlow
    { definition = myDefinition,
      run = \context payload -> runMine runtime context (myBody payload)
    }
```

`run` receives a `FlowRunContext`: the agent declaration, the resolved identity and the
identity the job carried, the session, the workflow name and run id, the delegating run and
session of a governed child, the triggering activity, the directory, the grant source, the
kernel's stores, the composed packs' validated settings, and the run's model. The kernel
installs its own interpreters around `run` and never names the pack's capability. Journal
every external effect of an interpreter under a `step` whose label starts with the pack's
name.

A pack reaches a model through `context.model`, a `RunModel` with one operation:

```haskell
completeJsonObject :: Text -> Text -> IO (Either Text Text)   -- system prompt, user prompt
```

It answers with the text of one JSON-object response, or a rendered refusal. The kernel
builds it from the run's behavior environment after the sanctioned profile narrowed it, so
a pack holds no provider, registry or option of its own.

`packs/flow-pack-practice-review` is the worked example: five capabilities in `bodies`,
their interpreters in the library, and `interpretReview` installing them from the context.

### Reading pinned repository evidence

A Flow can read exact files of a repository at one commit and cite them. The kernel provides
the capability; the pack declares where its body reads. Wrap the body with
`repositoryEvidenceFlow` and list its read sites, stable labels that start with the pack's
name:

```haskell
reviewSites :: [Text]
reviewSites = ["examples-review-first", "examples-review-second", "examples-review-third"]

repositoryReview :: (RepositoryEvidence :> es) => Value -> Eff es Value
repositoryReview _ = do
  first <- readRepositoryFile "examples-review-first" "reviews/first.md"
  ...

-- in the pack value's flows; the definition is a FlowDef as above
repositoryEvidenceFlow repositoryReviewDefinition reviewSites repositoryReview
```

`readRepositoryFile site path` returns an `EvidenceFile` (its UTF-8 `content`, its `bytes`, and a
`reference` naming the repository, the path and the SHA-256 of the raw bytes) or an
`EvidenceRefusal` such as `PathDenied` or `FileMissing`. The path cannot choose the repository,
the ref or a checkout. The agent's declaration names an operator policy with
`repositoryEvidence = Some "review"`; the worker resolves that policy's ref to a commit when it
admits the run, and every read in the run sees that commit. Each read is journaled under the
step `repository-evidence-<site>`, so a replay returns the committed result. Exceeding the
policy's file or byte limits, or reading an unlisted site, ends the run. Without a policy the
read returns `EvidenceDisabled`.

The operator allowlists paths, sets the limits and grants the agent in the worker
configuration; see [Read committed repository evidence from a Flow](../operations/repository-evidence.md)
and [ADR 0134](../adr/0134-durable-flows-read-repository-evidence-at-an-admitted-commit.md).
`packs/flow-pack-examples` owns the `repository-review` example.

### A setting a pack owns

The configuration surface is closed: an unknown key refuses to start. A pack that needs a
setting declares it, and only an executable composed with the pack accepts the key.

```haskell
attentionRecipientsSetting :: PackSetting
attentionRecipientsSetting =
  PackSetting
    { key = "practice_review.attention_recipients",
      environment = "SHIKIGAMI_PRACTICE_REVIEW_ATTENTION_RECIPIENTS",
      description = "Comma-separated practice-review owner mappings (...)",
      expectation = "a comma-separated unique map of owner or sorted owner+owner keys to recipient_... ids",
      shape = TextSetting,
      whenAbsent = Just SettingDefault {rule = "practice-review-attention-unmapped", reason = "...", value = String ""},
      validate = \case String raw -> void (parseAttentionRecipientMap raw); _ -> Left "not text"
    }
```

`TextSetting` reads one scalar as text. `JsonSetting` reads a structured value, a mapping in a
YAML file or JSON text in a flag or a variable, and hands `validate` that JSON. `whenAbsent =
Nothing` leaves the key optional and absent when unset.

List it in the pack's `settings`. A composed executable then accepts the key from a file,
`--set` or its environment variable, shows it in `--describe-config` and
`--explain-config`, and runs `validate` at start: a `Left` refuses to start and prints
`expectation`. The value reaches an interpreter as validated JSON,
`packSettingValue key context.settings` (`packSettingText` for a text setting), and the pack
decodes it with the parser `validate` ran. A setting is never required: it has a default or
is optional. Two
packs that declare one key, or a pack key that collides with a kernel key or variable, refuse
to start.

```text
$ shikigami-worker --config config.json --check-config          # stock: composes no pack
practice_review.attention_recipients: unknown key in file source config.json (YAML)
$ kikan-shikigami-worker --config config.json --explain-config
practice_review.attention_recipients = "architecture-council=recipient_triage"
  from file source config.json (YAML)
```

### A stream hook

A matched stream record normally becomes one run job. A pack whose flow observes a stream
can decide otherwise for the agents that run its flows, by setting `triggers`:

```haskell
triggers = noTriggerHooks {stream = Just (StreamHook decide)}

decide :: PackSettings -> StreamCandidate -> StreamDisposition
```

`decide` is pure. It answers `StreamOrdinary` (not this pack's concern: the ordinary job),
`StreamSkipped` with a bounded reason and a `Transaction ()` that records the skip, or
`StreamEvaluated` with a resource envelope, an already-owned check and a record of the
candidate. The stream consumer runs those transactions in its inbox transaction, allocates
the evaluation root and enqueues the run, so a record still commits exactly one durable
effect. Only `kikan-shikigami-consume-stream`, or another consumer composed with the pack,
consults the hook.

### Operator verbs

A pack lists `AdminVerb` values in `adminVerbs`: a name and an `optparse-applicative`
`ParserInfo (AdminContext -> IO ())`. A composed admin command mounts each after the
kernel's verbs and refuses a repeated name. A verb never sees the process configuration. It
is given an `AdminContext`: the validated pack settings, the objective settings with the
local operator, the workspace catalog, the agent declarations, a directory liveness check,
and `runStore`, which verifies the schema before it opens the store. `runStore` is rank-2,
so pattern-match it (`AdminContext {runStore}`) instead of using record-dot.

### Counting

`context.metrics` is a `PackMetrics`: `count event attributes`. The kernel counts it on
`shikigami.pack.events` and adds the `pack` attribute. Pass bounded tags only, never an
identifier, observed text or an error message.

### A level to sample

A counter says what happened in a run. A pack that must stay visible when no run happens,
as a sweep that stopped, lists a `PackGauge` in `gauges`: a bounded name and
`sample :: PackSettings -> Eff AppEffects (Either Text (Maybe Int64))`. The worker's
telemetry sampler reads it every fifteen seconds and records it on
`shikigami.pack.gauges` with the `pack` and `gauge` attributes. `Right Nothing` is no level
yet and records nothing; a `Left` is logged with its bounded reason.

### A funded schedule

A scheduled run starts with no resource root. A pack whose flow spends on a schedule sets
`triggers.schedule` to a `ScheduleHook`, a pure
`PackSettings -> ScheduleCandidate -> Either Text (Maybe ScheduledAllowance)`. `Left`
refuses the tick with a bounded reason, recorded as a run skip. `Right (Just allowance)`
has the scheduler enroll a root with the allowance's limits for exactly its principal and
bind it to the run, in the transaction that enqueues the job. `Right Nothing` lets the tick
run unfunded.

`packs/flow-pack-initiative` is the worked example of a stream hook, verbs and counting, and
`packs/flow-pack-watchdog` of a funded schedule and a gauge.

### Composing a pack into an executable

Stock executables compose the builtin pack and nothing else. A *distribution* is a package
of executables whose `main` passes packs to a role's entry point. Its command is the stock
`shikigami` front door with `agent run` and the administration plane composed with its
packs; every other plane is inherited. `packs/examples-distribution` is the whole of one,
the `shikigami-examples` command:

```haskell
main :: IO ()
main = do
  name <- orDie (mkProgramName "shikigami-examples")
  verbs <- orDie (traverse (mkCommandWord . Text.pack) (packVerbNames examples))
  door <-
    orDie $
      distributionFrontDoor name "Run and operate declared agents with the examples pack" $
        Distribution
          { packs = examples,
            admin = \invoked arguments -> runAdminAs invoked examples arguments,
            packVerbs = Set.fromList verbs
          }
  runFrontDoor door
  where
    examples = [examplesPack]
    orDie = either (die . Text.unpack) pure
```

Its top-level administration spellings are the stock ones plus its packs' verbs, so
`shikigami-examples flows` and `shikigami-examples admin flows` are the same command.

The [Kikan distribution](../../packs/kikan-shikigami/src-shared/Packs.hs) shares
the Kikan binding and four use-case packs across its roles. Its command,
`kikan-shikigami`, is built the same way, and its administration plane also
installs the fixture verbs. The worker and one-off entry points accept
these packs, and the binding supplies the Kafka intake roles. Composition
happens once at process start. Two packs with the
same name, flow name, task name or setting key refuse the start and name both owners, and a successful
start logs `flow.registry.composed` with each pack and its flows.

List what an executable was composed with, and run the flow:

```sh
cabal run shikigami-examples -- flows            # or: cabal run shikigami-examples -- admin flows
cabal run shikigami-examples -- agent run \
  --agent packs/flow-pack-examples/agents/at-risk-customer-flow.dhall \
  --payload '{"text":"we are going to cancel our plan"}'
```

```text
builtin   run-declared-tool         default-model=optional  slots=-
builtin   adaptive-delivery         default-model=optional  slots=adapt
examples  at-risk-customer          default-model=required  slots=-
...
{"event":"flow.selected","agent":"at-risk-customer","flow":"at-risk-customer","pack":"examples",...}
```

The stock `shikigami agent run` refuses the same manifest before it opens a session, and
names the flows it has:

```text
agent-run: unknown flow at-risk-customer; registered flows: run-declared-tool, adaptive-delivery
```

`shikigami admin agents validate` and the worker's boot check make the same refusal, so a manifest
naming a flow of a pack the executable lacks never becomes a failed run per trigger.

### The label inventory

`just keiro-gate` checks the core workflow specification and cannot yet see a label a pack
journals. Each pack therefore ships `test/golden/labels.txt`, the sorted list of every
durable label its flows journal, and a test that derives the list by running each branch
of each flow and compares. For the examples pack:

```text
emit-signal-examples-alert
emit-signal-examples-escalate
examples-classify
flow-examples-await-ack
recall-examples-risk-history
remember-examples-acknowledged
remember-examples-declined
remember-examples-escalated
```

A label is either the pack's own (`examples-classify`) or a kernel capability prefix
followed by the pack's key (`recall-examples-risk-history`). Changing the file is a change
to a durable contract; treat it as [Workflow versioning](../workflow-versioning.md) treats
a step rename.

The matching Dhall manifest is small because the behavior body is compiled Haskell:

```dhall
let Schema = ../../../schema/Agent.dhall

in  Schema.Agent::{
    , name = "at-risk-customer"
    , trigger =
        Schema.Trigger.Stream
          { match =
              { verb = None Text
              , source = None Text
              , subjectType = Some "ticket"
              , verbs = [ "ticket.received" ]
              }
          }
    , behavior = Schema.Behavior.Flow { name = "at-risk-customer" }
    }
```

This Flow issues its alert at an explicit lifecycle point with `emitSignal`. The returned JSON follows the usual [output rules](outputs.md), including the default when `outputs` is empty.

## Combinators

`currentActivity`

Returns the triggering `ActivityEnvelope`. Use this instead of reparsing the run job. The
worker supplies the original activity when available and synthesizes one for addressed runs.

`recall "label" (MemoryQuery text)`

Looks up prior kioku memories in the current agent scope. Use it before classification when
the flow should account for history.

`remember "label" value`

Records a kioku memory attached to the current flow session. Use it for durable notes such
as "acknowledged by X", "declined because Y", or "escalated after timeout".

`emitSignal "label" sink output`

Enqueues a sink intent into the transactional outbox from inside the workflow. This is for
mid-run effects such as "raise alert before waiting" or "send escalation after timeout".
It is permission-gated and replay-safe; it does not synchronously POST to the sink service.

`awaitAck stepName request`

The `Shikigami.Flow.Acknowledgement` capability parks the workflow until a human
approves, rejects, or the configured deadline fires. It returns:

```haskell
data Ack = Acknowledged Value | Declined Text | TimedOut
```

Use a playbook `Approval` step for a simple continue-or-stop gate. Use `awaitAck` in a Flow when approval, refusal and timeout need distinct branches.

## Lifecycle diagrams

Each flow carries a lifecycle diagram. Render it with an admin command composed with the
flow's pack:

```sh
cabal run shikigami-examples -- render-lifecycle packs/flow-pack-examples/agents/at-risk-customer-flow.dhall
```

The `at-risk-customer` diagram is:

```mermaid
stateDiagram-v2
    [*] --> Observed
    Observed --> SettledLow : ClassifyLowRisk / ε
    Observed --> AwaitingAck : ClassifyHighRisk / ε
    AwaitingAck --> Acknowledged : Acknowledge / ε
    AwaitingAck --> Escalated : DeadlineExpired / ε
    SettledLow --> [*]
    Acknowledged --> [*]
    Escalated --> [*]
```

The diagram is not just documentation. It is generated from the keiki transducer that the
test suite validates, so unreachable states, hidden inputs, and overlapping transitions can
be caught before the flow ships.

## Delivered Flow guides

These flows have dedicated setup or operating guidance. A flow owned by a pack runs only
from an executable composed with that pack, such as the `kikan-shikigami` distribution's:

| Flow | Owner | Guide | Admission boundary |
| --- | --- | --- | --- |
| `run-declared-tool` | kernel (builtin) | [Durable CLI steps](declared-tools.md#tools-as-durable-steps) | Local-operator grant, matching CLI tool and arguments, bounded deadline |
| `adaptive-delivery` | kernel (builtin) | [Finite adaptive delivery](adaptive-delivery.md) | Objective/assignment association, finite root and cutoff, permitted worker catalog |
| `shikumi-decision-example` | `flow-pack-examples` | [Typed decisions](typed-decisions.md) | Admitted model aliases and per-decision permissions |
| `repository-review` | `flow-pack-examples` | [Repository evidence](../operations/repository-evidence.md) | Granted evidence policy, commit pinned at admission, path and byte limits |
| `architecture-practice-router`, `opentelemetry-practice-review` | `flow-pack-practice-review` | [Architecture-practice reviews](architecture-practice-reviews.md) | Declared delegation catalog, sanctioned profile, pinned evidence |
| `propose-work` | `flow-pack-initiative` | [Unrequested work](unrequested-work.md) | Verified observer, bounded source allowance, human acceptance or standing policy |
| `watchdog-sweep` | `flow-pack-watchdog` | [Watchdog notices](watchdog.md) | Scheduled verified principal, bounded observation scope and independent allowance |

The watchdog observes work and emits advisory findings. It cannot intervene in an
objective or grant a recurring mandate. The proposer may create an objective after
acceptance; autonomous funding and dispatch require a matching standing policy.

## At-risk customer

The teaching flow is `at-risk-customer`, owned by `packs/flow-pack-examples` and declared
at:

```sh
packs/flow-pack-examples/agents/at-risk-customer-flow.dhall
```

It classifies incoming ticket activity. Low-risk input returns a low-risk result and emits
no sink outbox message. High-risk input emits an alert, parks for acknowledgement, and then
either records the acknowledgement branch or escalates after the configured deadline.

Validate the manifest with:

```sh
cabal run shikigami-examples -- validate packs/flow-pack-examples/agents/at-risk-customer-flow.dhall
```

The stock `shikigami admin agents validate` refuses it, because the stock command composes only the builtin pack.
