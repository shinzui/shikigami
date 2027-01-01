---
id: 182
slug: tell-the-thread-and-the-operator-when-a-conversation-turn-fails
title: "Tell the thread and the operator when a conversation turn fails"
kind: exec-plan
created_at: 2026-12-31T04:17:47Z
intention: "intention_01mb552s75eserqr5q918cmsgf"
provenance:
  created_by:
    model: "claude-fable-5-2"
    harness: "claude-code"
    at: 2026-12-31T04:17:47Z
  revisions:
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-31T04:48:45Z
      mode: "update"
      note: "Added Milestone 3: admin conversations show lists failed turns from a new table"
    - model: "claude-opus-5-6"
      harness: "claude-code"
      at: 2027-01-01T20:33:36Z
      mode: "update"
      note: "Live run confirmed the silent failure and the dead thread; linked IR-37 for what this plan does not cover"
---

# Tell the thread and the operator when a conversation turn fails

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).
Implement this plan from its first milestone to its last without stopping for confirmation
between milestones. Pause only for something that needs the user's judgment, such as a
material deviation from this plan.


## Purpose / Big Picture

A person mentions an agent in a Danwa thread. The agent's model call fails, because the
provider rejects the key or the endpoint refuses the connection. Today nothing happens that
anyone can see. No reply appears in the thread. The worker's log holds one line,
`worker.conversation.accepted`, and nothing after it. The reason is stored only in a database
table, under the name `ExecutionOutputInvalid`, which does not describe it. This is
[FRIC-171](../friction-log/171-a-conversation-turn-whose-model-call-fails-ends-with-no-reply-and-no-log-line.md).

Reading the code for this plan showed a second effect, which the friction entry does not
mention. After one failed turn, the agent stops answering in that thread. Every later message
replays the old failure and is dead-lettered with the old reason, even after the key is fixed.

After this change a failed turn is a turn that ended, and five things are true:

- The thread gets one short, fixed notice from the agent, such as "I could not answer this
  message: the model call failed. The operator's log has the reason."
- The worker logs one `conversation.turn_failed` line that names the agent, the conversation,
  the message, a cause and the reason, and a counter records it.
- `shikigami admin conversations show <conversation>` lists the failed turn: when it failed,
  which agent, which message, the cause and the reason. It still does so after the log is
  gone.
- The reason says what happened. A provider failure reads `model call failed: …` with the
  provider's own message, not `ExecutionOutputInvalid`.
- The next message in the same thread is answered as usual, with the thread's history intact.

To see it working, run the Danwa distribution with a model endpoint that refuses connections
and mention an agent. The notice appears in the thread, the line appears in the log, and
`shikigami admin conversations show` lists the failed turn. Point the worker at a working
endpoint, mention the agent again in the same thread, and its answer arrives.


## Progress

- [ ] M1. A durable execution whose provider fails ends as a failed model call, with the
  provider's message, and not as invalid output. Accepted when the new test in
  `ExecutionSelectionWorkflowSpec` passes and `cabal test shikigami-core-test
  shikigami-core-postgres-test` is green.
- [ ] M2. A failed conversation turn is journaled, tells the thread once, and leaves the
  conversation open for the next message. Accepted when the six tests named in Validation
  pass, `just keiro-gate HEAD` reports no breaking change, and `just api-baseline` passes.
- [ ] M3. `shikigami admin conversations show` lists a conversation's failed turns, the
  latest first and at most twenty, from a table written with each failure's journal record.
  Accepted when the tests named in Validation pass and both migration suites are green.
- [ ] M4. The worker logs `conversation.turn_failed` and counts
  `shikigami.conversation.turn_failures` once for each failed turn. Accepted when the worker
  test passes.
- [ ] M5. A live run shows the notice, the log line, the failed turn in the operator's
  command, and the later answer. The guides, the workflow-versioning note and an ADR are
  published, and FRIC-171 is resolved.


## Surprises & Discoveries

- On 2027-01-01, before any milestone started, a live run confirmed both effects this plan
  describes ([evidence](../evidence/plan-182/quiet-conversations.md)). A refused model connection
  left only `worker.conversation.accepted` in the log. After the model was repaired, the next
  message in the same thread was dead-lettered with `ExecutionOutputInvalid`.
- The same run showed quiet conversations that this plan does not explain: a wake that was
  granted while the worker was stopped, and a peer name that was refused.
  [IR-37](../improvement-requests/show-why-a-peer-conversation-went-quiet.md) asks for those.


## Decision Log

- Decision: A failed turn ends like a finished turn. The workflow records the failure, then
  waits for the next message or the idle timeout, exactly as it does after an answer.
  Rationale: Today a failed turn completes the workflow, and a completed workflow cannot run
  again under its id, so the thread is dead for that agent. Waiting as usual keeps every
  existing rule: a message that arrived during the turn is processed next, the idle timeout
  still closes the session, and the session's history is kept. The alternative, ending the
  epoch on each failure, would drop the thread's history and lose a message that arrived
  while the turn was failing.
  Date: 2026-12-30
- Decision: The agent posts a fixed notice in the thread, chosen by the cause. The provider's
  text never goes into the thread.
  Rationale: The friction is silence. [Plan 178](178-let-agents-hold-bounded-peer-conversations-through-danwa.md)
  already decided that an addressed agent must not stay "silent with no visible reason". A
  provider's error text is written for operators and can echo request content, so it stays in
  the log. The notice mentions nobody, so it wakes no peer and uses none of a round's wakes.
  Date: 2026-12-30
- Decision: The notice is the message's one reply. It uses the delivery id a real answer to
  that message would use, and it is not recorded as an assistant turn in the session.
  Rationale: One message gets one visible outcome per agent, whatever is retried later. The
  session is what the model reads as history and what memory is distilled from. A sentence
  the runtime wrote does not belong there. The person's question stays in the history
  unanswered, which is the truth.
  Date: 2026-12-30
- Decision: The new behavior sits behind a new workflow patch,
  `shikigami-conversation-turn-failure-v1`, with the old behavior kept as its false branch.
  Rationale: `docs/workflow-versioning.md` rule 2 requires a patch for any new step in a
  declared workflow body, and [ADR-1](../adr/0001-declare-only-what-the-runtime-executes.md)
  requires the guard to be real. A conversation starts a new generation for each message, so
  every thread takes the new branch from its next message on.
  Date: 2026-12-30
- Decision: A provider failure gets its own execution error, `ExecutionModelCallFailed`. The
  driver's attempts stay as they are: a failed response is still followed by the bounded
  repair turns the policy allows, and only the final name changes.
  Rationale: The name is what makes the log line useful. Whether a failed provider call
  should be retried, and how often, is a separate decision with its own cost, and this plan
  does not need it.
  Date: 2026-12-30
- Decision: The queue's treatment of the delivery does not change. A failure known while the
  delivery is being handled still dead-letters it, and a delivery already accepted stays
  acknowledged.
  Rationale: The run ledger and the dead-letter archive keep meaning what they mean today.
  Date: 2026-12-30
- Decision: `shikigami admin conversations show` lists failed turns. Each one is a row in a
  new table, `shikigami.conversation_turn_failures`, written in the transaction that stores
  the turn's journal record.
  Rationale: The user asked for this on 2026-12-30. It replaces the first draft's decision to
  leave the command alone. A log line can be missed or rotated away, and this command is
  where an operator already asks why a thread went quiet. The command reads tables and never
  a journal: lanes, the round and the replies are rows. Reading `turn-failed` records out of
  keiro's journal would tie the command to keiro's storage and make it walk every generation
  of every epoch. `shikigami.conversation_round_replies` is the precedent: the same key,
  written by the turn and read by the command.
  Date: 2026-12-30
- Decision: The command prints each failed turn's reason, the same bounded text the worker
  logs.
  Rationale: The cause alone, such as `model_call_failed`, does not say what to fix, and the
  log may be gone. The reason is one line of at most 512 characters with credentials removed,
  and only the operator sees it. The command still prints no message text.
  Date: 2026-12-30
- Decision: The cause, the stored record and the table's write live in a new exposed module,
  `Shikigami.Agent.Conversation.Failure`.
  Rationale: The conversation module defines no SQL. `Round.hs` and `Lane.hs` each keep one
  concept of a conversation beside its rows, and this follows them. The set of exposed core
  modules is a pinned surface whose rule calls a new module a reviewed change, so the pin is
  updated in the same commit and the commit message names it.
  Date: 2026-12-30


## Outcomes & Retrospective

(To be filled during and after implementation.)


## Context and Orientation

### Terms

Shikigami runs agents. An **agent** is declared in a Dhall file and has a **behavior**, such
as a `Skill` (instructions a model follows). A **conversation turn** is one run of an agent in
answer to one message that mentions it, in a thread of the Danwa chat service.

Each turn runs inside a **durable workflow**, a Haskell computation run by the keiro library
so that it survives a crash. The workflow keeps a **journal**: each `step` either runs its
action and stores the result under the step's name, or finds a stored result and returns it.
Running the workflow again replays the journal and continues after the last stored step. A
workflow that waits for something is **suspended**. The **resume worker** is the loop that
runs suspended workflows again when what they wait for arrives. An **awakeable** is a named
promise a workflow waits on, which something outside completes.

The conversation workflow is `rotatingConversation` in
`shikigami-core/src/Shikigami/Agent/Conversation.hs`. It handles one message per
**generation**. After a turn it waits on the `next-message` awakeable. A new message completes
the awakeable and the workflow starts its next generation (`continueAsNew`). If nothing
arrives within the idle timeout (30 minutes by default), the workflow closes its memory
session and completes. A **lane** is one agent's place in one conversation, and it names the
workflow instance. The lane's **epoch** is a counter that goes up when the idle timeout ends
an instance, so the next message starts a new instance under a new id.

A `Skill` turn does not call the model inside the conversation workflow. It admits an
**execution**, a child workflow in `shikigami-core/src/Shikigami/Execution/Driver.hs` that
owns the model calls. Each call is a queued job run by
`shikigami-core/src/Shikigami/Execution/Executor.hs`. The conversation workflow suspends
until the child finishes.

A reply is not sent by the workflow. The workflow writes a **sink intent** to the **outbox**,
a table whose rows another worker delivers to Danwa at least once.

A **patch** is keiro's way to change a workflow while instances are running. It is a named
yes-or-no decision stored once per generation. Generations that began before the patch get
"no" and keep the old code path.

### What happens today when the model call fails

This trace comes from reading the code. The first test of each milestone confirms it before
anything is changed.

1. The message arrives as a job. `runConversationTurn` in
   `shikigami-workers/src/Shikigami/Agent/RunJob/Worker.hs` starts the workflow. The workflow
   admits the execution, suspends on it, and the worker logs `worker.conversation.accepted`
   and acknowledges the job.
2. The executor calls the provider. The baikai client library returns a failure as a response
   with an error in it, and does not throw. `captureAssistant` in
   `shikigami-core/src/Shikigami/Execution/Transcript.hs` keeps it in the stored assistant
   message, in the field `failure :: Maybe (Retryability, Text)`.
3. The driver's `decide` function treats the failed response as an answer to validate.
   `validateTerminalOutput` in `shikigami-core/src/Shikigami/Execution/Policy.hs` rejects it,
   the store proposes a "format repair" (asking the model to answer again), and when no more
   repairs are allowed the driver ends the execution with `ExecutionOutputInvalid`. The
   provider's own message is still in the stored response, but nothing reads it.
4. The resume worker runs the conversation workflow again. `runConversationSkillStep` gets
   `Left "ExecutionOutputInvalid"`. `rotatingConversation` cancels the `next-message`
   awakeable and returns the `Left`. Keiro marks the workflow completed. This happens inside
   keiro's resume loop, which reports only its own errors, so nothing is logged and nothing
   is posted.

### What the same code does to the next message

The workflow is now completed, and the lane's epoch has not moved, because only the idle
timeout moves it. The next message in the thread addresses the same workflow id. Nothing is
waiting for it, the instance is not live, so `runConversationTurnWithExecution` starts the
workflow with the new message. Keiro replays the completed journal, which still holds the
first message and its failure, and returns the old `Left`. The worker logs
`worker.conversation.dead_lettered` with `ExecutionOutputInvalid` and dead-letters the new
message. This repeats for every later message.

A message that arrives while the failing turn is still running is lost in a similar way. It
completes the `next-message` awakeable and its job is acknowledged, and then the workflow
ends without reading it.

### Where the pieces are

- `shikigami-core/src/Shikigami/Agent/Conversation.hs` holds the workflow, the functions that
  submit and drive a turn (`submitConversationTurnWithExecution`, `driveConversationTurn`,
  `completedTurn`, `loadConversationResult`), the reply (`recordAssistantTurnAndEnqueueReply`,
  `prepareConversationReplySinkIntent`), and `ConversationEvent`, the type of the things a
  turn reports to its process through `ConversationEnv.observe`.
- `shikigami-workers/src/Shikigami/Workers/Config.hs` has `observeConversation`, which turns
  each `ConversationEvent` into log lines and metrics. It runs wherever the workflow runs,
  including the resume worker, which is why it is the right place for the new log line.
- `shikigami-core/src/Shikigami/Telemetry/Metrics.hs` defines the counters.
- `shikigami-core/src/Shikigami/Sink/Intent.hs` has `journalPreparedSinkIntent`, which
  appends a journal record and enqueues an outbox row in one database transaction. The new
  step copies this pattern.
- `domain/shikigami/conversation.keiro` declares the conversation workflow's steps. The
  generated modules under `shikigami-core/src/Shikigami/Conversation/Generated/` and
  `shikigami-core/data/shikigami.topology.json` are produced from it.
- `shikigami-core/src/Shikigami/Behavior/Error.hs` has `boundedBehaviorDetail`, which makes a
  text one line, at most 512 characters, and removes common credential spellings.
- `shikigami-core/src/Shikigami/Agent/Conversation/Inspection.hs` has `inspectConversation`,
  which reads what `shikigami admin conversations show` prints: the lanes from
  `shikigami.conversation_lanes`, the round from `shikigami.conversation_rounds`, and the
  latest 20 decisions about waking peers from `shikigami.conversation_round_replies`. It
  reads tables and never a journal. `shikigami-core/src/Shikigami/Agent/Conversation/Round.hs`
  writes the last two tables from inside a turn's transaction.
- `shikigami-server/src/Shikigami/Server/Command/Conversations.hs` has `renderConversation`,
  the text form of that view. With `--json` the command prints the view's JSON form.
- `shikigami-migrations/sql-migrations/` holds the database schema as numbered SQL files.
  The file `manifest` lists them in order, and `migrations.lock` holds one SHA-256 line for
  each. `shikigami-migrations/expected-schema.txt` is a reviewed snapshot of the schema they
  produce. A worker or a command refuses to start against a database whose applied
  migrations differ from the ones it was built with.

### Rules this work must follow

`AGENTS.md` requires that any change to a workflow body under
`shikigami-core/src/Shikigami/Agent/` follows [docs/workflow-versioning.md](../workflow-versioning.md).
The parts that apply here are: a new step in a declared body needs a new `patch` block with a
real false branch (rule 2), a stored step result must keep decoding into its type (rule 7),
and a patch id is declared in `domain/` and gated by `just keiro-gate`.

`AGENTS.md` also requires new code and tests in Haskell, and record fields without a type
prefix (`cause`, `detail`, not `turnFailureCause`).

### Architecture decisions that apply

- [ADR-1](../adr/0001-declare-only-what-the-runtime-executes.md): the keiro specification
  declares only what the runtime executes. The declared patch must guard a real branch.
- [ADR-22](../adr/0022-the-journal-ends-at-enqueue-and-receipts-own-delivery-truth.md): the
  workflow's journal ends when a reply is enqueued, and delivery receipts record what was
  sent. The notice is enqueued the same way and is not sent from the workflow.
- [ADR-58](../adr/0058-conversation-acceptance-and-wakes-retain-their-generation.md): a
  message is acknowledged once its turn or its wake is recorded, and a repeated delivery
  observes the accepted turn. A repeated delivery of a failed message must observe the
  recorded failure.
- [ADR-112](../adr/0112-observed-content-is-evidence-and-never-instruction.md): text observed
  from outside is evidence and never instruction. The provider's error text is kept as a
  bounded diagnostic and is not shown to agents or people in the thread.
- [ADR-158](../adr/0158-each-agent-has-its-own-lane-in-a-conversation-and-a-person-bounds-how-often-agents-wake-each-other.md):
  each agent has its own lane, and a person bounds how often agents wake each other. The
  notice addresses no peer, so it cannot extend an exchange.

### Related work

[FRIC-173](../friction-log/173-a-skill-turn-spends-five-one-second-resume-passes-besides-its-model-call.md)
records that a turn spends several one-second resume passes. It affects how soon the notice
appears and is not part of this plan. A plan for it, numbered 181, was being drafted when this
one was written. The two do not depend on each other.


## Plan of Work

### Milestone 1: a provider failure keeps its own name

At the end of this milestone an execution whose provider fails ends with a failure that names
the model call and carries the provider's message. Nothing else about the execution changes.

Add a constructor to `ExecutionError` in `shikigami-core/src/Shikigami/Execution/Transcript.hs`,
at the end of the type so the existing JSON tags are untouched:

```haskell
  | -- | The provider answered with a failure or could not be reached, and no
    -- further attempt is admitted. The text is one line of at most 200
    -- characters with credentials removed.
    ExecutionModelCallFailed !Retryability !Text
```

`Retryability` is defined in `shikigami-core/src/Shikigami/Execution/Coordinate.hs` and is
already stored in journals as part of the assistant message. `ExecutionError` is stored in
journals too, through `ExecutionDriverResult`. Adding a constructor keeps every stored value
decoding. A binary from before this change cannot decode the new value, so this change is
rolled forward and not back, as rule 9 of the versioning document says of patches.

In `decide` in `shikigami-core/src/Shikigami/Execution/Driver.hs`, find the arm that handles
`NeedValidation ref` when the outcome is `ModelReturned assistant _`. Every path in that arm
that would end the execution with `ExecutionOutputInvalid` must end it with the new error
when `assistant.failure` is `Just`. That includes the `otherwise` branch after the repair
limits and an `ExecutionOutputInvalid` that comes back from `admitModel`. `tryError` is
already imported there. Build the error with one helper beside `decide`:

```haskell
-- | The failure a failed provider response ends an execution with.
modelCallFailure :: (Retryability, Text) -> ExecutionError
modelCallFailure (retry, message) =
  ExecutionModelCallFailed retry (Text.take 200 (boundedBehaviorDetail message))
```

The limit is 200 characters because `stopExecution` in
`shikigami-core/src/Shikigami/Execution/Store.hs` refuses a reason whose JSON is longer than
1024 bytes, and one character can take four bytes.

The compiler will name any function that matches every `ExecutionError` constructor. Give the
new constructor the treatment its neighbors get there.

Write the test first and watch it fail with `Just ExecutionOutputInvalid`. In
`shikigami-core/test-postgres/Shikigami/ExecutionSelectionWorkflowSpec.hs`, add "a Skill whose
provider fails ends as a failed model call". Model it on the existing case "a new pending
Skill refuses a retired binding before model dispatch", and use `withHttpWithFailure True`,
the fixture whose provider answers every request with status 500 and the message
`fixture failure`. Run the agent workflow until it suspends, drive the execution with
`driveExecutionChild`, and require `phase == Failed` and a failure that matches
`ExecutionModelCallFailed _ detail`, where `detail` contains the provider's message as baikai
renders it. Require at least one provider request. If `driveExecutionChild` runs out of its 20
steps because of the repair turns, raise the number for this test.

Add the JSON of the new constructor to `shikigami-core/test/Shikigami/WireCompatSpec.hs`, the
suite that pins stored encodings.

### Milestone 2: a failed turn is recorded, told to the thread, and survived

At the end of this milestone a turn that fails writes a `turn-failed` record, enqueues the
notice in the same transaction, reports a `TurnFailed` event, and waits for the next message.
All changes are in `shikigami-core/src/Shikigami/Agent/Conversation.hs` unless a file is
named.

**Types.** Add these in a new module,
`shikigami-core/src/Shikigami/Agent/Conversation/Failure.hs`, and export them again from
`Shikigami.Agent.Conversation`. List the module beside
`Shikigami.Agent.Conversation.Inspection` in both module lists of
`shikigami-core/shikigami-core.cabal`. Milestone 3 adds this concept's table to the same
module.

```haskell
-- | Why a turn ended without an answer. Closed, because it labels a metric.
data TurnFailureCause
  = -- | The provider refused the call or could not be reached.
    ModelCallFailed
  | -- | The model answered, and the answer failed the output policy or the
    -- completion checks.
    ModelOutputRejected
  | -- | Policy, authority, a profile or model selection refused the turn.
    TurnRefused
  | -- | Anything else.
    TurnBroken
  deriving stock (Eq, Ord, Show, Enum, Bounded, Generic)

-- | @model_call_failed@, @model_output_rejected@, @refused@ or @failed@.
turnFailureCauseText :: TurnFailureCause -> Text

-- | A turn's failure before it is recorded. The detail has been through
-- 'boundedBehaviorDetail'.
data TurnFailure = TurnFailure {cause :: !TurnFailureCause, detail :: !Text}

-- | What the @turn-failed@ step stores.
data FailedTurn = FailedTurn
  { messageId :: !(DeclarationCoordinate "conversation-message"),
    cause :: !TurnFailureCause,
    detail :: !Text,
    sessionId :: !SessionId,
    -- | Whether the notice was enqueued, or why it was not.
    notice :: !SinkResult
  }
  deriving stock (Eq, Show, Generic)

-- | What the thread is told. The reason stays in the log.
failureNotice :: TurnFailureCause -> Text

-- | One word for what became of the notice: @enqueued@, @denied@,
-- @authorization_failed@, @skipped@, @failed@, @rejected@, @delivered@ or
-- @stubbed@, one for each 'SinkOutcome' constructor.
noticeLabel :: SinkResult -> Text
```

`TurnFailureCause` is stored as the text `turnFailureCauseText` gives, with a parser that
refuses any other text. `FailedTurn` uses the generic record encoding. Pin both in
`WireCompatSpec`. The four notices are:

```text
ModelCallFailed      I could not answer this message: the model call failed. The operator's log has the reason.
ModelOutputRejected  I could not answer this message: my answer did not pass its checks. The operator's log has the reason.
TurnRefused          I could not answer this message: the request was refused before I could work on it. The operator's log has the reason.
TurnBroken           I could not answer this message. The operator's log has the reason.
```

Add a constructor to `ConversationEvent`:

```haskell
  | -- | A turn ended without an answer. Reported once, when its record is
    -- first stored.
    TurnFailed {lane :: !Lane, failed :: !FailedTurn}
```

**Classifying a failure.** `processRotatingTurn`, `admitConversationExecution`,
`processSelectedTurn` and `runConversationSkillStep` return `Either Text …` between steps.
Change the left side of these internal results to `TurnFailure`. Do not change the type any
step stores: `admit-conversation-skill` still stores `Either Text ExecutionStart` and
`run-behavior-v2` still stores `Either Text Value`. The classification is made after the step
returns:

- The overlay check, a profile that cannot be resolved, a refused model selection, an
  execution environment that cannot be built, an objective policy refusal and a refused
  `admit-conversation-skill` are `TurnRefused`.
- The `Left` from `readExecutionResult` is an `ExecutionError` before it is rendered.
  `ExecutionModelCallFailed _ text` is `ModelCallFailed` with the detail
  `"model call failed: " <> text`. `ExecutionOutputInvalid` and `ExecutionTaskFailed` are
  `ModelOutputRejected`. `ExecutionPolicyRefused`, `ResourceAdmissionRefused`,
  `ReplayReadRefused` and `ExecutionCommandRefused` are `TurnRefused`. The rest are
  `TurnBroken`. The three storage errors still throw `TransientBehaviorFailure` as they do
  now, so the resume worker retries them.
- A `Left` from `run-behavior-v2` and the "requires a Skill" case are `TurnBroken`.

Every detail keeps the text it has today, passed through `boundedBehaviorDetail`, except the
model-call case above. Existing tests that look for `unknown task` or the overlay message in
a failure's detail must still pass unchanged.

**The workflow.** In `rotatingConversation`, the success path and the new failure path share
one tail. Extract it:

```haskell
-- | Wait for the next message or the idle timeout, after a turn that ended.
parkAfterTurn ::
  ConversationEnv -> ResolvedAgentIdentity -> AgentDecl -> ConversationSeed ->
  ConversationStart -> AwakeableId -> Eff (Workflow : AppEffects) ConversationWake ->
  SessionId -> Either Text ConversationTurnResult ->
  Eff (Workflow : AppEffects) (Either Text ConversationTurnResult)
```

It arms the idle timeout, awaits the wake, rotates on `NextMessage`, and on `IdleTimedOut`
ends the epoch and returns the outcome it was given. `completeEpoch` changes to take the
session id and that outcome, because a failed turn has no `ConversationTurnResult` to read the
session from. The `idle-timeout` step keeps its name and its stored type.

The failure arm becomes:

```haskell
Left failure -> do
  handled <- Workflow.patch (Workflow.PatchId "shikigami-conversation-turn-failure-v1")
  if handled
    then do
      failed <- recordFailedTurn env recordedIdentity decl start.initialMessage failure
      parkAfterTurn env recordedIdentity decl seed start aid awaitWake failed.sessionId (Left failed.detail)
    else do
      -- A generation that began before the patch ends as it always did.
      _ <- cancelAwakeable aid
      pure (Left failure.detail)
```

The patch is asked only on the failure path, as the objective-tracking patch is asked only on
its own path, so a turn that succeeds writes nothing new.

**Recording the failure.** `recordFailedTurn` does three things.

First it gets the session with the step the turn already uses,
`step (StepName "resolve-session") …`. If the turn failed after that step, replay returns the
stored id. If it failed before, the step runs now. No new label is needed, and
`resolveSession` is safe to repeat.

Second it prepares the notice with `prepareConversationReplySinkIntent`, giving it
`channelReply channel msg []` as the output and `failureNotice failure.cause` as the text.
The empty list means nobody is mentioned. Do not call `decideReply`, which reserves wakes, and
do not call `recordAssistantTurnAndEnqueueReply`, which writes a session turn. A notice the
agent has no grant to post comes back from preparation as a denied `SinkResult` with nothing
to enqueue. That is stored in the record and reported, and it is not an error.

Third it appends the `turn-failed` record and enqueues the notice in one transaction, the way
`journalPreparedSinkIntent` in `shikigami-core/src/Shikigami/Sink/Intent.hs` does:
`prepareJournalAppend` for `StepRecorded "turn-failed" (toJSON failed) now`, then
`runTransaction`. When the append is new, enqueue with `enqueuePreparedSinkIntentTx` and
return the record. When the record is already there, decode and return the stored one and
enqueue nothing. Treat a refused or conflicting append as that function does. Both
`prepareJournalAppend` and `enqueuePreparedSinkIntentTx` are already imported in this module.

After the transaction, and only when the append was new, call
`env.observe TurnFailed {lane, failed}`. A crash between the commit and this call loses one
log line and nothing else: the record and the notice exist. This is the same choice
`enqueueSinkIntentBatch` makes with its `onCommitted` callback.

**Reading the outcome back.** A caller that asks about a message must now find a recorded
failure as well as a recorded answer. Replace `loadConversationResult` with one reader that
looks in the same two generations for either label and matches the message:

```haskell
data TurnOutcome = TurnAnswered !ConversationTurnResult | TurnDidNotAnswer !FailedTurn

loadTurnOutcome ::
  ConversationEnv -> Lane -> DeclarationCoordinate "conversation-message" -> IO (Maybe TurnOutcome)
```

Use it in the three places that read a result: the start of `drive` in
`runConversationTurnWithExecution`, the `ContinuedAsNew` arm of `driveConversationTurn`, and
`completedTurn`. `TurnDidNotAnswer failed` becomes
`Left (ConversationPermanentFailure failed.detail)`. `conversationJobOutcome` in the worker is
not changed, so such a delivery is dead-lettered with that detail, as a failure known at
delivery is today.

**The declaration.** In `domain/shikigami/conversation.keiro`, add the patch after the
`turn-result` step:

```text
    step turn-result -> ConversationTurnResult
    patch shikigami-conversation-turn-failure-v1 {
      step turn-failed -> FailedTurn
    }
    await next-message -> ConversationWake
```

Regenerate with `just keiro-scaffold`. It rewrites the generated modules and
`shikigami-core/data/shikigami.topology.json`, and then compares them with the git index. The
first run after a change to `domain/` therefore ends with "the committed generated layer is
out of date". Stage the regenerated files with `git add` and run it again, and it passes. Add
the patch id to the hand-written conformance expectations in
`shikigami-core/src/keiro-dsl-conformance.workspace.shikigami/src/KeiroConformance/Expectations.hs`
and to the set asserted in `shikigami-core/test-postgres/Shikigami/WorkflowVersioningSpec.hs`.
The id reaches `shikigamiActivePatches` through the generated runtime module. Do not add it to
a second list by hand.

**Tests.** Write the first one before the change and confirm that its second message comes
back with the first message's failure. Each is named in Validation and Acceptance. Two
fixtures need a small addition:

- `withChat` in `shikigami-core/test-postgres/Shikigami/ConversationRoundSpec.hs` runs agents
  whose answers come from a script. Add a switch to `Chat`, an `IORef (Maybe RunError)`, that
  makes the program task return that error. `ProgramInputFailed "fixture refusal"` is a
  permanent error. The fixture already collects `ConversationEvent`s in `chat.events` and
  reads the outbox with `posted`.
- `withHttpFrames` in `ExecutionSelectionWorkflowSpec.hs` fixes the provider to succeed or
  fail for a whole test. Add a variant whose failure is read from an `IORef Bool`, so a test
  can make the provider work after it has failed.

Two existing tests in `shikigami-core/test-postgres/Shikigami/AgentWorkflowSpec.hs` state
today's behavior. "arms the next promise before running the behavior" ends by asserting that
a failed turn withdraws the promise it armed. That assertion and the comment above the test
must change: the promise now stays pending and `turn-failed` is stored. "conversation
permanent v2 failure completes as a replayable typed failure" must pass unchanged.

### Milestone 3: the operator's command lists failed turns

At the end of this milestone `shikigami admin conversations show <conversation>` prints the
conversation's failed turns, and `--json` carries them.

**The table.** Create the migration with `just new-migration conversation-turn-failures`.
The recipe takes the next number, which is 0070 unless another change has taken it, creates
the file under `shikigami-migrations/sql-migrations/` and appends it to `manifest`. Keep the
header the recipe wrote and add:

```sql
-- A turn of one agent in one conversation that ended without an answer. The
-- workflow's journal holds the full record. This table is what
-- `shikigami admin conversations show` reads.
CREATE TABLE IF NOT EXISTS shikigami.conversation_turn_failures (
  conversation_id text NOT NULL,
  message_id text NOT NULL,
  agent_name text NOT NULL,
  cause text NOT NULL CHECK (cause IN ('model_call_failed','model_output_rejected','refused','failed')),
  -- One line of at most 512 characters, with credentials removed.
  detail text NOT NULL,
  -- What became of the notice to the thread, as one word.
  notice text NOT NULL,
  failed_at timestamptz NOT NULL,
  PRIMARY KEY (conversation_id, message_id, agent_name)
);

CREATE INDEX IF NOT EXISTS conversation_turn_failures_latest
  ON shikigami.conversation_turn_failures (conversation_id, failed_at DESC);
```

The key and the index are those of `shikigami.conversation_round_replies` in
`0069-conversation-rounds.sql`. No recipe maintains `migrations.lock`, so rebuild it with the
command in Concrete Steps, and regenerate `shikigami-migrations/expected-schema.txt` as shown
there.

**The write.** In `Failure.hs` add:

```haskell
-- | Keep a failed turn where the operator's command reads it. Run it in the
-- transaction that stores the turn's journal record. A message that fails
-- again for the same agent keeps its first row.
rememberFailedTurn :: Lane -> FailedTurn -> UTCTime -> Tx.Transaction ()
```

It is one `INSERT … ON CONFLICT (conversation_id, message_id, agent_name) DO NOTHING`,
written as `insertReplyStmt` in `Round.hs` is. It stores `turnFailureCauseText failed.cause`,
`Text.take 512 failed.detail` and `noticeLabel failed.notice`. The conflict clause is
required. The same message can reach a new workflow instance after an idle timeout, and a
second insert without the clause would abort the step's transaction on every retry.

In `recordFailedTurn`, call it in the branch where the journal append is new, beside
`enqueuePreparedSinkIntentTx`, with the time the journal record carries. The record, the row
and the notice then commit together or not at all. No step is added, so the declaration and
the patch stay as Milestone 2 left them.

**The read.** In `shikigami-core/src/Shikigami/Agent/Conversation/Inspection.hs` add and
export:

```haskell
data FailureView = FailureView
  { agent :: !Text,
    -- | The message that got no answer.
    messageId :: !Text,
    -- | @model_call_failed@, @model_output_rejected@, @refused@ or @failed@.
    cause :: !Text,
    -- | The reason, as the worker logged it.
    detail :: !Text,
    -- | What became of the notice to the thread, such as @enqueued@ or @denied@.
    notice :: !Text,
    failedAt :: !UTCTime
  }
  deriving stock (Eq, Show)

failureViewLimit :: Int
failureViewLimit = 20
```

`ConversationView` gains `failures :: ![FailureView]`, the latest first and at most
`failureViewLimit`. `inspectConversation` fills it with one more statement in the transaction
it already runs, ordered by `failed_at DESC, message_id, agent_name` with the limit as a
parameter, as `selectRepliesStmt` is. The view's columns are text, as `ReplyView`'s are, so
this module does not import the workflow. The JSON form gains the key `failures`, a list of
objects with the keys `agent`, `messageId`, `cause`, `detail`, `notice` and `failedAt`. No
existing key changes. Correct the module's header comment: the view holds ids, names and a
failed turn's reason, and no message text.

`inspectConversation` returns `Nothing` for a conversation with no lane. A failed turn always
has one, because `claimTurnLane` claims the lane before the workflow starts.

**The text form.** In `renderConversation` in
`shikigami-server/src/Shikigami/Server/Command/Conversations.hs`, print a blank line and this
section after the round's part, whether or not the conversation has a round:

```text
failed turns, latest first
  2026-06-27T00:00:00Z  planner  model_call_failed  notice enqueued  answering msg_9
    model call failed: fixture failure
```

Each failed turn takes two lines, and the second is its reason, indented four spaces. A
conversation with no failed turn gets the one line `failed turns  none`.

### Milestone 4: the worker logs and counts the failure

In `shikigami-core/src/Shikigami/Telemetry/Metrics.hs` add a counter beside `peerWakes`:

```haskell
-- | Turns that ended without an answer, by cause.
recordTurnFailure :: (MonadIO m) => ShikigamiMetrics -> Text -> m ()
```

The instrument is `shikigami.conversation.turn_failures`, with the unit `{turn}` and one
attribute, `cause`, whose values are the four texts of `turnFailureCauseText`.

In `observeConversation` in `shikigami-workers/src/Shikigami/Workers/Config.hs`, add the arm
for `TurnFailed`. It records the counter and logs one line at error level with the event
`conversation.turn_failed` and these fields: `agent`, `conversation`, `message`, the run id
under `Log.runIdKey` (the lane's workflow id, from `conversationWorkflowId lane`), `cause`,
`detail`, and `notice`. `notice` is `noticeLabel failed.notice`, the word the table stores,
such as `enqueued` or `denied`. The comment on that function already states the rule:
metrics carry no ids, and logs carry ids and names and no message text. The detail is a
diagnostic, not message text, and it is already bounded and stripped of credentials.

Add a test in `shikigami-workers/test/` that passes a `TurnFailed` event to
`observeConversation` and checks the log line's event, level and fields. Export the function
if it is not exported. `capturingLogger` in `shikigami-core/test/Shikigami/AgentLoaderSpec.hs`
shows how a test captures log lines, and `shikigami-workers/test/Shikigami/TelemetrySpec.hs`
shows how a test builds metrics.

### Milestone 5: a live run, the guides, and the records

Run the two example agents of `packs/danwa-distribution/agents/peers` against a live Danwa
server, as [the guide](../user/danwa-agents.md) describes, with a model endpoint that refuses
connections. Mention `planner`. Then give the worker an endpoint that answers and mention
`planner` again in the same thread. Concrete Steps has the commands. Save the transcript in
`docs/evidence/plan-182/failed-turn.md`: the thread's messages, the `conversation.turn_failed`
line, the output of `shikigami admin conversations show`, and the later answer.

In `docs/user/danwa-agents.md`, under "When no answer arrives", say that an agent whose turn
fails posts a notice, name the `conversation.turn_failed` line and its `cause` values, and
say that a later mention in the same thread is answered once the cause is fixed. Add a row to
that section's table for the notice. Under "See why an exchange stopped", add the
`failed turns` section to the example output, say what its columns are, and change the
sentence that says the command prints ids and names: it also prints a failed turn's reason,
and still no message text.

The command is described in two more places. In `docs/operations/operator-cli.md`, the
paragraph under "Why did these agents stop answering each other?" lists what the command
prints: add the latest 20 failed turns with their cause and reason. In
`docs/capabilities/addressed-conversations.md`, the sentence that says the command prints
how the wakes were used gains "and which turns failed".

In `docs/workflow-versioning.md`, add a short section beside "Playbook outcomes" that
describes the `shikigami-conversation-turn-failure-v1` patch: what the true branch stores,
that the false branch ends the workflow as before, and that `ExecutionModelCallFailed` cannot
be read by an older binary.

Write `docs/adr/0159-a-conversation-turn-that-fails-is-a-turn-that-ended.md` in the form the
other ADRs use (a numbered title, Date, Status, Context, Decision, Consequences). Use the
next free number if 159 is taken, and add the ADR to `docs/adr/README.md` if that file lists
them. It records the first four decisions of this plan's Decision Log, and that failed turns
are kept in a table which the operator's command reads.

Resolve FRIC-171 with the friction script, then fill in Outcomes & Retrospective.


## Concrete Steps

All commands run from the repository root, `/Users/shinzui/Keikaku/bokuno/shikigami`, inside
`nix develop`, with PostgreSQL running as
[the getting-started guide](../user/getting-started.md) describes. A fresh clone needs
`git submodule update --init` first.

Record provenance once, before the first edit to this plan:

```bash
bun agents/skills/exec-plan/record-provenance.ts revision \
  --plan docs/plans/182-tell-the-thread-and-the-operator-when-a-conversation-turn-fails.md \
  --model <your-model-id> --harness <name> --mode implement --note "Implementation started"
```

Milestone 1:

```bash
cabal build shikigami-core
cabal test shikigami-core-postgres-test --test-options='-p "failed model call"'
cabal test shikigami-core-test shikigami-core-postgres-test
```

Before the change the first test fails with a line like this, and after it passes:

```text
expected: Just (ExecutionModelCallFailed …)
 but got: Just ExecutionOutputInvalid
```

Milestone 2, with the change not yet committed, so that the gate compares the working tree
with the last commit:

```bash
just keiro-scaffold || true   # regenerates, then reports the files as uncommitted
git add shikigami-core/src/Shikigami/Conversation/Generated shikigami-core/data/shikigami.topology.json
just keiro-scaffold           # passes once the regeneration is staged
cabal build all
cabal test shikigami-core-postgres-test --test-options='-p "/fail/"'
cabal test shikigami-core-test shikigami-core-postgres-test
just keiro-gate HEAD
just api-baseline
```

`just keiro-gate HEAD` must end without a `BREAKING` finding. The diff reports the new patch
and the step inside it. `just api-baseline` runs the same gate against the tag
`api-baseline-v1` and checks the pinned surfaces. It reports `core-exposed-modules`, because
`Shikigami.Agent.Conversation.Failure` is new. Pin that surface again and name it in the
commit message:

```bash
just api-baseline-pin core-exposed-modules
just api-baseline
```

If it reports another pinned export list that gained a name, read that surface's `rule` in
`api-baseline/surfaces.dhall`. Where the rule allows additions, pin it the same way. Where it
does not, keep the new name out of that module.

Milestone 3. Create the migration, write the SQL of Plan of Work into the file the recipe
names, then rebuild the lock and the schema snapshot:

```bash
just new-migration conversation-turn-failures
(cd shikigami-migrations/sql-migrations \
  && while IFS= read -r f; do shasum -a 256 "$f"; done < manifest > migrations.lock)
just migration-schema-isolation
cabal test shikigami-migrations-test
SHIKIGAMI_REGENERATE_EXPECTED_SCHEMA=1 cabal test shikigami-migrations-smoke
git diff shikigami-migrations/expected-schema.txt
cabal test shikigami-migrations-smoke
```

The lock is one `shasum` line for each file in `manifest`, in the manifest's order. The diff
of `expected-schema.txt` must add lines for `conversation_turn_failures` and its index, and
change nothing else. If it shows anything else, do not commit it: find what else changed the
schema first. Then the code and its tests:

```bash
cabal build all
cabal test shikigami-core-postgres-test --test-options='-p "failed turn"'
cabal test shikigami-server-test --test-options='-p "failed turn"'
cabal test shikigami-core-test shikigami-core-postgres-test shikigami-server-test
just api-baseline
```

`just api-baseline` passes without a new pin here. The command's usage text has not changed,
and no pinned export list covers `Shikigami.Agent.Conversation.Inspection`.

Milestone 4:

```bash
cabal test shikigami-workers-test --test-options='-p "turn_failed"'
cabal test shikigami-workers-test
```

Milestone 5, the live run. Follow steps 1 to 3 of `docs/user/danwa-agents.md` and its section
"Let agents ask each other" to create the database, start Danwa, set
`SHIKIGAMI_AGENTS_DIRECTORY=packs/danwa-distribution/agents/peers` and
`SHIKIGAMI_SINKS_DANWA_PEERS`, and grant both agents `danwa.conversation`. Start the worker
with an endpoint nothing listens on:

```bash
SHIKIGAMI_BEHAVIOR_BASE_URL=http://127.0.0.1:9 \
  cabal run shikigami-danwa-worker -- --set authorization.actions.mode=danwa-grants 2> worker.log
```

Start the consumer as the guide shows, then mention `planner` with the `curl` commands of the
guide's step 4. Within about fifteen seconds the thread and the log show the failure:

```bash
curl -s "$D/conversations/$C/messages" | jq -c '.. | objects | select(has("author")) | {author, content}'
grep conversation.turn_failed worker.log
```

```text
{"author":"part_01h455vb4pex5vsknk084sn02s","content":"Hello"}
{"author":"part_01h455vb4pex5vsknk084sn02q","content":"I could not answer this message: the model call failed. The operator's log has the reason."}
```

The log line has `"cause":"model_call_failed"`, the agent `planner`, the conversation and
message ids, and a `detail` that begins `model call failed:`.

The operator's command lists the same failure:

```bash
cabal run shikigami-danwa -- admin conversations show "$C"
```

```text
conversation  conv_…

lanes (shikigami.conversation)
  planner  epoch 0  conversation~conv_…

round         none: no agent with peers has replied

failed turns, latest first
  2026-12-31T…Z  planner  model_call_failed  notice enqueued  answering msg_…
    model call failed: …
```

Stop the worker. Start it again with an endpoint that answers. No API key is needed and none
should be asked for. `OPENAI_API_KEY` on this machine is rejected with 401, and the worker
refuses CLI providers
([ADR-140](../adr/0140-cli-sessions-are-turn-mapped-model-providers-behind-a-per-run-mcp-bridge.md)).
Put a small OpenAI-compatible HTTP endpoint on localhost around baikai's CLI provider
(`claudeCliProvider`), which uses the Claude Code login, and set `SHIKIGAMI_BEHAVIOR_BASE_URL`
to it. Turn the CLI's tools, settings and MCP servers off, give each call a deadline, and
pass earlier turns on. Keep this helper out of the repository. Mention `planner` again in the
same thread, on a new message. Its answer appears, and no new `conversation.turn_failed`
line is written. Run `admin conversations show` once more: the failed turn is still listed,
and the answer is now among the replies. Stop the processes you started by their saved
process ids, and drop the database you created.

Validate the documents and close the friction entry:

```bash
just user-docs-validate
just capabilities-validate
bun agents/skills/exec-plan/record-friction.ts update --id FRIC-171 --status resolved \
  --resolution "A failed turn posts a notice, logs conversation.turn_failed with its cause, is listed by admin conversations show, and leaves the conversation open." \
  --change "Resolved by plan 182" --model <your-model-id> --harness <name>
```

Commit at each milestone with a Conventional Commits message and both trailers:

```text
fix(conversation): record a failed turn and keep the conversation open

ExecPlan: docs/plans/182-tell-the-thread-and-the-operator-when-a-conversation-turn-fails.md
Intention: intention_01mb552s75eserqr5q918cmsgf
```


## Validation and Acceptance

Acceptance is the behavior below. Every test named here must fail, or not exist, before its
milestone and pass after it.

Milestone 1, in `ExecutionSelectionWorkflowSpec.hs`:

- "a Skill whose provider fails ends as a failed model call". A provider that answers 500
  leaves the execution `Failed` with `ExecutionModelCallFailed` and the provider's message,
  and the provider was called at least once.

Milestone 2:

- In `ConversationRoundSpec.hs`, "a turn that fails tells the thread once, and the next
  message is answered". With the failure switch on, the first message's turn returns a
  permanent failure whose detail contains `fixture refusal`. The outbox holds one row, from
  the addressed agent, that mentions nobody and carries `failureNotice TurnBroken`.
  `chat.events` holds exactly one `TurnFailed`. Delivering the same message again returns the
  same failure and adds no row and no event. With the switch off, a second message from the
  person is answered: the outbox has a second row, the workflow's first generation holds
  `turn-failed`, its second holds `turn-result`, and the answer's session id equals the
  failed turn's.
- In `ConversationRoundSpec.hs`, "a message that arrives while a turn is failing is answered
  after it". The program task delivers a second message with
  `Conversation.deliverConversationInput` and then fails. The outbox ends with the notice for
  the first message and an answer to the second.
- In `ExecutionSelectionWorkflowSpec.hs`, "a conversation whose provider fails posts a notice
  and answers once the provider works". This is the path FRIC-171 describes. The first
  message is accepted, its execution fails as in Milestone 1, and running the turn returns a
  permanent failure whose detail begins `model call failed:`. One `TurnFailed` with the cause
  `ModelCallFailed` is observed, and the outbox holds one notice. After the provider is
  switched to succeed, a second message is accepted and answered, and the request the
  provider received for it contains the first message's text, which shows that the history
  was kept.
- In `AgentWorkflowSpec.hs`, the changed "arms the next promise before running the
  behavior": after the failed turn the journal holds `turn-failed` and no `turn-result`, and
  one awakeable is pending. "conversation permanent v2 failure completes as a replayable
  typed failure" passes unchanged.
- In `AgentWorkflowSpec.hs`, "an idle timeout after a failed turn closes the session and
  opens a new epoch", modeled on "opens a new epoch after idle timeout, chaining session
  lineage" with `testConversationEnvIdle` and a one-second window. After the timeout the
  session is completed, the lane's epoch is 1, and a new message is answered in a new
  session that names the old one as its predecessor.
- In `AgentWorkflowSpec.hs`, "a generation that began before the failure patch ends as
  before", modeled on `oldShapeReplay` in
  `shikigami-core/test-postgres/Shikigami/ObjectiveWorkflowSpec.hs`. It writes only an
  `ingest-start` record for an agent whose task is missing, resumes the workflow, and
  requires that `patch:shikigami-conversation-turn-failure-v1` is stored as `false`, that no
  `turn-failed` record and no outbox row exist, and that no awakeable is pending.
- `WorkflowVersioningSpec` lists the new patch id, `WireCompatSpec` pins the three new
  encodings, `just keiro-gate HEAD` reports no breaking change, and `just api-baseline`
  passes.

Milestone 3:

- In `ConversationRoundSpec.hs`, "an operator sees a failed turn with its cause and reason".
  With the failure switch on, one message from a person fails. `inspectConversation` then
  lists one failed turn: the agent `heartbeat`, the message's id, the cause `failed`, a
  detail that contains `fixture refusal`, and the notice `enqueued`. Delivering the same
  message again leaves one. With the switch off, a second message is answered, the failed
  turn is still listed, and the view's JSON contains neither message's text.
- In `ConversationRoundSpec.hs`, "an operator is shown the latest twenty failed turns".
  Twenty-one rows are written with `rememberFailedTurn`, for twenty-one messages at
  increasing times, one of them with a detail of 600 characters. `inspectConversation`
  returns twenty, the latest first, and no detail is longer than 512 characters. Writing one
  of them again with another cause changes nothing and raises no error.
- In `ExecutionSelectionWorkflowSpec.hs`, the Milestone 2 test of a failing provider also
  reads the conversation and finds one failed turn, with the cause `model_call_failed` and a
  detail that begins `model call failed:`.
- In `shikigami-server/test/Shikigami/Server/CommandSpec.hs`, "a conversation's failed turns
  are shown with their cause and reason". A view with no round and one failed turn renders
  the `failed turns, latest first` section with its two lines. The existing case "a
  conversation is shown with its lanes, its round and why its agents stopped" gets an empty
  `failures` and two more expected lines, a blank one and `failed turns  none`.
- `cabal test shikigami-migrations-test shikigami-migrations-smoke` passes. The lock matches
  the files, and the reviewed change to `expected-schema.txt` adds only the new table and
  its index.

Milestone 4, in `shikigami-workers-test`:

- "a failed turn is logged as conversation.turn_failed". One `TurnFailed` event produces one
  error-level line with that event name and the fields `agent`, `conversation`, `message`,
  the run id, `cause`, `detail` and `notice`.

Milestone 5:

- The live transcript in `docs/evidence/plan-182/failed-turn.md` shows the notice in the
  thread, the `conversation.turn_failed` line with `model_call_failed`, the failed turn in
  the output of `shikigami admin conversations show`, and an answer to a later mention in
  the same thread.
- `just user-docs-validate` and `just capabilities-validate` pass, and FRIC-171 has the
  status `resolved`.

Before the final commit, run the whole set once more on the final tree:

```bash
cabal build all
cabal test shikigami-core-test shikigami-core-postgres-test shikigami-workers-test
cabal test shikigami-server-test shikigami-migrations-test shikigami-migrations-smoke
cabal test danwa-pack danwa-distribution
just keiro-gate HEAD^
just api-baseline
```

Not required by this plan, and recorded here only as a proposal: ending an execution at once
when the provider says the failure cannot succeed on a retry.


## Idempotence and Recovery

Every command above can be run again. `just keiro-scaffold` rewrites the generated modules
from `domain/`, and the tests create their own databases.

The new step is safe to repeat. The `turn-failed` record, the table's row and the notice are
written in one transaction, so a crash leaves all or none, and a replay that finds the record
writes nothing. The row's insert ignores a conflict, so a message that fails again in a later
workflow instance keeps its first row and cannot abort the step. `resolve-session` is the
existing step and already repeats safely.

The migration's statements use `IF NOT EXISTS`, so applying it again changes nothing. Until
it is committed, its SQL file may still change. After each change, rebuild `migrations.lock`
with the command in Concrete Steps, run `touch shikigami-migrations/shikigami-migrations.cabal`
so that the copy embedded in the binaries is rebuilt, and regenerate the schema snapshot. The
tests create their own databases and need nothing more. A database you kept that applied an
earlier draft refuses to start with a checksum mismatch: drop it and create it again. Once the
migration is committed, never edit the file. Add another migration.

The table is not pruned, as `shikigami.conversation_round_replies` is not. It gains one row
for each failed turn, with a reason of at most 512 characters, and the command reads twenty.

A failed turn recorded by a build between Milestones 2 and 3 has a journal record and no
row, so the command does not list it. Only a development database can hold one.

A generation that was suspended when the new binary starts has no stored patch set that names
the new id, so it takes the false branch and fails as before. Its thread takes the new branch
from the next message that starts a new workflow instance. A thread already broken by an
earlier failure is not repaired by this plan: its workflow is completed and its epoch does
not move. In a development database, the simplest remedy is a new thread.

Do not deploy a binary from before this plan against a database this one has written to. It
cannot decode `ExecutionModelCallFailed`, and it lacks the true branch of the patch. It also
refuses to start, because the database holds a migration it does not know.

If `just keiro-gate` reports `WorkflowBodyChanged`, the new step is outside its patch block
in `domain/shikigami/conversation.keiro`. Move it inside, scaffold again, and rerun the gate.

The live run creates a database, a Danwa thread and several processes. Save each process id
when you start it and stop it with `kill <pid>`. Never stop a process by name.


## Interfaces and Dependencies

No new library is needed. The work uses keiro's `Workflow.patch`, `prepareJournalAppend`
and `runTransaction`, which the conversation module already imports.

New and changed names, all in `shikigami-core` unless noted:

- `Shikigami.Execution.Transcript.ExecutionError` gains
  `ExecutionModelCallFailed !Retryability !Text`. It is stored in journals.
- A new exposed module, `Shikigami.Agent.Conversation.Failure`, exports
  `TurnFailureCause (..)`, `turnFailureCauseText`, `TurnFailure (..)`, `FailedTurn (..)`,
  `failureNotice`, `noticeLabel` and `rememberFailedTurn`. The pinned surface
  `core-exposed-modules` gains the module. `FailedTurn` is stored in journals under the step
  `turn-failed`.
- `Shikigami.Agent.Conversation` exports those types again, and `ConversationEvent` gains
  `TurnFailed {lane :: !Lane, failed :: !FailedTurn}`.
- The table `shikigami.conversation_turn_failures` is new, with one row for each agent and
  message, created by the migration `conversation-turn-failures`. Its `cause` column accepts
  the four texts of `turnFailureCauseText`, so a fifth cause needs a migration that widens
  the check.
- `Shikigami.Agent.Conversation.Inspection` exports `FailureView (..)` and
  `failureViewLimit`, and `ConversationView` gains `failures :: ![FailureView]`.
- `shikigami admin conversations show` prints a `failed turns` section, and its `--json`
  form gains the key `failures`. Its arguments and its other JSON keys do not change.
- The workflow patch id `shikigami-conversation-turn-failure-v1` is declared in
  `domain/shikigami/conversation.keiro` and is permanent once a journal has stored it.
- `Shikigami.Telemetry.Metrics` gains `recordTurnFailure` and the counter
  `shikigami.conversation.turn_failures` with the attribute `cause`.
- The worker (`shikigami-workers`) logs the event `conversation.turn_failed`.

Unchanged on purpose: `ConversationTurnFailure`, `ConversationSubmission`,
`conversationJobOutcome`, the stored types of every existing step, the workflow's name and
ids, and the usage of `shikigami admin conversations show`.

Revision, 2026-12-30: `shikigami admin conversations show` now lists failed turns, because
the user asked for it. The first draft left that as a proposal. The change adds Milestone 3,
a table written with each failure's journal record and read and printed by the command. It
moves the failure types into a module of their own, which holds the table's write. The
worker's log line is now Milestone 4 and the live run Milestone 5.
