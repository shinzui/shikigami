---
id: 181
slug: resume-a-workflow-as-soon-as-it-has-work-instead-of-once-a-second
title: "Resume a workflow as soon as it has work instead of once a second"
kind: exec-plan
created_at: 2026-12-31T04:16:08Z
intention: "intention_01mb54zqngebysdxza6nb1axgq"
provenance:
  created_by:
    model: "claude-fable-5-2"
    harness: "claude-code"
    at: 2026-12-31T04:16:08Z
---

# Resume a workflow as soon as it has work instead of once a second

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).
Implement this plan from its first milestone to its last without stopping for confirmation
between milestones. Pause only for something that needs the user's judgment, such as a
material deviation from this plan.


## Purpose / Big Picture

When an agent answers with a skill, Shikigami makes the model call inside a durable
execution, and that execution moves forward one phase at a time. Each phase waits for the
next pass of the worker's resume loop, and the loop sleeps one second after every pass. A
turn whose model answers at once therefore takes about 5.5 seconds that are nothing but
waiting: 4.5 seconds across the execution's five phases, and 1 second before the
conversation or run that asked for it continues. This is friction entry
[FRIC-173](../friction-log/173-a-skill-turn-spends-five-one-second-resume-passes-besides-its-model-call.md),
measured in [docs/evidence/plan-178/two-agents.md](../evidence/plan-178/two-agents.md).

After this plan the resume loop runs its next pass at once whenever the last pass moved a
workflow, and when nothing is runnable it wakes on the database's own notification that
something was written, with the one-second wait kept only as a fallback. The same turn then
spends well under a second in resume passes. What is left is one wait of up to a second for
the run queue to hand the model call to its executor, which this plan does not change.

Someone can see it working in three ways. A test starts a chain of six workflow passes,
each made runnable by the one before, under a loop whose fallback wait is five seconds, and
the chain finishes in under two. The worker logs one `worker.resume.burst` line for each run
of back-to-back passes, with how many passes ran and how long they took. And the journal of
one live skill turn shows its `advance-execution` records tens of milliseconds apart, where
they were one second apart before.


## Progress

- [ ] M1: A child workflow that the resume loop finds before its parent has written its
  first input waits for that input instead of crashing. Accepted when the new tests in
  `shikigami-core-postgres-test` pass and `just keiro-gate cbcf67cb` reports no finding.
- [ ] M2: The pacing policy and the loop that follows it exist in `shikigami-workers` and
  are tested without a database. Accepted when the `resume pacing` tests pass.
- [ ] M3: The worker runs that loop on the store's notifications, and each run of passes is
  logged and counted. Accepted when the Postgres-backed `resume chain` tests pass: a
  six-pass chain and an outside wake both finish without a fallback wait.
- [ ] M4: One live skill turn is measured, the evidence, the documents and an ADR are
  written, and FRIC-173 is marked resolved. Accepted when the execution's resume overhead is
  under 1.5 seconds, where it was 5.5.


## Surprises & Discoveries

(None yet.)


## Decision Log

- Decision: Fix the wait in the worker's resume loop, and leave the execution's phases as
  they are.
  Rationale: The cost is the one-second sleep between passes, not the passes. A pass is a
  few database round trips. Folding the five phases into fewer generations would change a
  declared workflow body, which after the API baseline needs a `patch` and a kept old branch
  (`docs/workflow-versioning.md`), and it would undo the rule of
  [ADR 0055](../adr/0055-execution-drivers-rotate-around-accepted-work.md) that each
  generation records one advance action. The loop change needs neither.
  Date: 2026-12-30

- Decision: Shikigami owns the continuous loop. It is built from Keiro's released single
  pass (`resumeWorkflowsOnce`) and wake signal (`Keiro.Wake`), not from Keiro's own
  push-aware runner (`runWorkflowResumeWorkerPush`).
  Rationale: Keiro's runner fixes the effect row to a bare store, and Shikigami's registry
  needs its full `AppEffects`. It also has no hook after a pass, runs the next pass only
  when a notification echoes back, and has no bound on how often it runs. Owning the loop
  lets the next pass follow at once, puts a floor and a ceiling on it, and lets each pass be
  reported. No Keiro change or version bump is needed: both pieces are in the pinned
  0.29.0.0.
  Date: 2026-12-30

- Decision: The loop has three bounds, fixed in code: a fallback wait of 1 second when
  idle, a settle gap of 20 milliseconds before a pass that a notification asked for, and a
  limit of 64 back-to-back passes after which the loop rests for the whole fallback wait
  and logs a warning. None of them is an operator setting.
  Rationale: The fallback keeps today's worst case when a notification is lost. The store
  notifies on every append to any stream, so without a floor a burst of unrelated appends
  would run a discovery pass for each. A workflow that appends on every pass forever is a
  bug that today costs one append a second; the limit keeps it visible and bounded instead
  of letting it spin. A setting is a public surface to keep stable, and nothing yet shows
  that a deployment needs to tune these. The values live in one record with a checked
  constructor, so a setting can be added later without changing the loop.
  Date: 2026-12-30

- Decision: A child found before its first input waits for it (`awaitStep`) instead of
  throwing, in every workflow family that receives its input from its parent after it is
  spawned. The declarations in `domain/shikigami/*.keiro` do not change and no `patch` is
  added.
  Rationale: A parent makes the child discoverable in one transaction and writes its input
  in the next. Today a pass lands in that gap about once in several hundred spawns, the
  child's first run throws, and Keiro retries it two seconds later. A loop that runs passes
  back to back and wakes on the parent's own appends would land there often, which would
  make some turns slower than they are now. The mandate cycle already waits in this way
  (`freshWorkflow` in `shikigami-core/src/Shikigami/Mandate/Workflow.hs`). The label, its
  type and its position stay the same, a recorded input replays exactly as before, and only
  the case with no record and no known input changes, from a crash to a wait. No instance
  in flight can tell the difference, so rule 4 of `docs/workflow-versioning.md` asks for no
  patch.
  Date: 2026-12-30

- Decision: The resume loop still has no liveness heartbeat.
  Rationale: One pass can last as long as the longest step of every workflow it advances,
  so no staleness bound is both safe and useful. A bound that is too short would restart a
  healthy worker in the middle of a model call. The loop keeps the fail-fast cover of
  [ADR 0019](../adr/0019-a-loop-that-stops-stops-the-process.md), and gains a log line and a
  counter.
  Date: 2026-12-30

- Decision: The run queue's one-second poll is out of scope.
  Rationale: FRIC-173 names the resume passes and sets the path through Danwa, Kafka and
  the run queue apart. The poll decides how soon every queued job starts and how often an
  idle worker queries the database, which is a different trade. After this plan it is the
  largest wait left in a skill turn, at up to one second, and M4 records its size so that a
  later plan can decide.
  Date: 2026-12-30


## Outcomes & Retrospective

(To be filled during and after implementation.)


## Context and Orientation

This section explains the parts of Shikigami and Keiro that the work touches. Paths are
relative to the repository root unless they name another project.

### The terms

Shikigami runs each agent run and each conversation as a **durable workflow**: a Haskell
computation executed by the Keiro library so that it survives a crash. Keiro keeps a
**journal** for each workflow instance, an append-only list of records in PostgreSQL. A
`step` in the workflow body runs an action and appends its result under a name. When the
body runs again, a step whose name is already in the journal returns the recorded result
without running. A workflow can end a **generation** with `continueAsNew`, which starts a
fresh journal for the same instance and carries a small seed value across. A workflow can
also **suspend**, which means its run returns while it waits for something outside it: a
timer, a signal, or a child workflow.

The **resume worker** is the loop that notices a workflow has work to do and runs it. One
**pass** asks the database which instances are runnable and runs each one until it finishes,
suspends, or ends its generation. Keiro's `resumeWorkflowsOnce` is one pass. It returns a
`ResumeSummary`, whose `advanced` field counts the instances whose durable state moved in
that pass. An instance that only replayed its journal and suspended again does not count.

A **skill turn** is one answer by an agent whose behavior is a skill: a prompt, a model and
optional tools. Shikigami runs the turn as a child workflow named `shikigami.execution`,
which this plan calls the **execution child**. Its parent is the agent run
(`shikigami.agent-run`) or the conversation (`shikigami.conversation`) that needs the answer.

The **run queue** is the PGMQ queue `shikigami_run_jobs`. It carries run requests and also
the **operation job** that tells an executor to make one model or tool call.

### How a skill turn runs today

The parent workflow runs first, directly on the queue worker's thread. It reaches
`requestExecution` in `shikigami-core/src/Shikigami/Execution/Driver.hs`, which spawns the
execution child, appends the child's first input to the child's journal under the name
`ingest-execution`, and suspends until the child reports a result.

The child's body is `runDriver` in the same file. Each generation restores its seed, reads
`ingest-execution`, and records exactly one step named `advance-execution`, whose result
says what to do next: finish, wait for an operation to be observed, ask for a tool approval,
or end the generation so that the next one can look again. The model call itself does not
happen in the workflow. The driver accepts an operation and then submits an attempt, which
puts an operation job on the run queue. An executor outside the workflow makes the call,
stores the outcome and writes a wake record into the child's journal (`publishWake` in
`shikigami-core/src/Shikigami/Execution/Store.hs`). Later generations see the committed
outcome, validate it, finish the execution and report the result. For one model call with
no tools, FRIC-173 counted five `advance-execution` records. The exact branch each
generation takes is in `decide` in `Driver.hs`.

Nothing runs the child except the resume worker, which finds it through the registry in
`shikigami-core/src/Shikigami/Workflow/Registry.hs`. Every generation therefore waits for a
pass. `Shikigami.Execution.Foreground` runs the same body directly for foreground callers.
It is not on the worker's path.

The worker's loop is `runResumeWorker` in
`shikigami-workers/src/Shikigami/Agent/Workflow/Resume.hs`. It calls Keiro's
`runWorkflowResumeWorkerWith`, which is this loop:

```haskell
runWorkflowResumeWorkerWith opts registry = forever $ do
  _summary <- (Just <$> resumeWorkflowsOnce opts registry) `catchError` ... `catchSync` ...
  liftIO (threadDelay (pollInterval opts))
```

`pollInterval` is one second and Shikigami does not change it. The sleep happens after
every pass, including a pass that has just made the next generation runnable. That is the
whole of FRIC-173. The measurement in `docs/evidence/plan-178/two-agents.md` splits one
7.1-second hop between two agents like this:

| Part | Seconds |
| --- | --- |
| The decision is stored, and Danwa accepts the reply | 0.7 |
| The mention reaches the other agent's run queue and its turn starts | 1.0 |
| The skill's execution, one phase for each one-second resume pass | 4.5 |
| The conversation resumes and stores the reply | 1.0 |

This plan addresses the last two rows. The first two belong to the outbox publishers and
the run queue.

### What Keiro already offers

Keiro is `mori://shinzui/keiro`, pinned at 0.29.0.0 in `cabal.project`. Find its source with
`mori registry show shinzui/keiro --full`. The files below are relative to that project; an
artifact-level URI for a source file is pending.

`keiro/src/Keiro/Workflow/Resume.hs` exports `resumeWorkflowsOnce`, the single pass, and
`ResumeSummary`. It says that a caller who repeats passes should continue while
`advanced > 0` and stop when it is zero.

`keiro/src/Keiro/Wake.hs` exports `WakeSignal`, `wakeSignalFromStore` and `neverWake`. The
event store sends a PostgreSQL `NOTIFY` on every append to any stream, and one listener
connection for each store fans it out inside the process. `wakeSignalFromStore` takes its
own cursor on that channel and opens no connection. `waitForWake signal micros` blocks until
a notification arrives or the timeout passes, and says which. Notifications that arrive
while nobody is waiting are kept, so none is lost between a pass and the wait after it. A
`NOTIFY` can be dropped when the listener reconnects, so it can only shorten a wait and must
never be the only thing that starts a pass. `neverWake` only ever times out, which is what a
test uses to prove that the loop does not depend on notifications.

Every event that makes a workflow runnable is a journal append: a child's input, a wake
record, a child's result written into its parent's journal, and the records of a generation
that ends. Each one therefore sends a notification.

The worker holds a store for the life of the process: `AppEnv.store` in
`shikigami-core/src/Shikigami/App.hs` is `Just` in
`shikigami-workers/src/Shikigami/Workers/Command/Worker.hs`. A role whose `store` is
`Nothing` has no listener to borrow and must fall back to `neverWake`.

### A hazard that a faster loop would make common

`requestExecution` makes the child discoverable and writes its input in two transactions.
Keiro's `spawnChild` records the spawn and marks the child `running`, and only afterwards
does `appendJournalEntry` write `ingest-execution`. A pass that finds the child in between
runs `runDriver` with no input, and this line throws:

```haskell
start <- step (StepName "ingest-execution") (maybe (throwIO (userError "execution resumed without its admitted start")) pure (seed.start <|> initial))
```

Keiro records a crash and will not try the instance again for two seconds
(`recordCrashTx` in `keiro/src/Keiro/Workflow/Instance.hs`). With a pass each second this
gap of a few milliseconds is rarely hit. A loop that wakes on the parent's own appends and
runs passes back to back would hit it often, and each hit would cost that turn two seconds
and log a crash.

The same shape is in three other families: `ingest-approval` in
`shikigami-core/src/Shikigami/Agent/Approval/Workflow.hs` (`ingestApproval` throws),
`ingest-session` in `shikigami-core/src/Shikigami/WorkerSession/Workflow.hs`, and
`ingest-adaptive` in `shikigami-core/src/Shikigami/Coordination/Workflow.hs`. Whether a
pass can reach each of these in the gap depends on how its parent writes the input, which
this plan's research confirmed only for the execution child. M1 checks the others. The mandate
cycle already does the right thing. `freshWorkflow` in
`shikigami-core/src/Shikigami/Mandate/Workflow.hs` reads its input with
`awaitStep (StepName "ingest-mandate-cycle") (pure ())`, and its comment says why: a child
can be discovered between spawn and input publication, and absence should suspend without
failing. `awaitStep name arm` returns the recorded value when there is one. Otherwise it
runs `arm` and suspends, and the append that later writes that name makes the instance
runnable again. Keiro checks the step index once more before suspending, so an input that
lands during the run is not missed. M1 applies this to the families above before the loop
gets faster.

### Rules that govern this work

[docs/workflow-versioning.md](../workflow-versioning.md) is the standard for any change to
a workflow body. Since the API baseline (tag `api-baseline-v1`) a declared body changes only
behind a `patch`, a kept step name must keep decoding into the same type, and `just
keiro-gate` must report no breaking finding. M1 edits four bodies. It keeps every label,
type and position, and changes only what happens when the input is absent. The
specifications under `domain/shikigami/` are not edited. M2 to M4 touch no workflow body.

[ADR 0019](../adr/0019-a-loop-that-stops-stops-the-process.md) says that a worker loop
which ends, by throwing or by returning, takes the process down, and that the resume loop
restarts its runner with a capped backoff (`runResumeLoop` and `ResumeRetry` in `Resume.hs`).
The new loop runs inside that same restart policy and must never return normally.

[ADR 0055](../adr/0055-execution-drivers-rotate-around-accepted-work.md) is why the
execution child advances one action for each generation and why the model call runs outside
the workflow. [ADR 0054](../adr/0054-execution-attempts-own-dispatch-fences-and-generation-wakes.md)
is why the wake belongs to one generation.
[ADR 0057](../adr/0057-skill-parents-admit-frozen-assignments-and-await-execution-children.md)
is why a skill's parent waits for an execution child at all.
[ADR 0001](../adr/0001-declare-only-what-the-runtime-executes.md) says that a workflow
specification declares only what the runtime executes, which is why M1 must leave the
declared shape true.

`AGENTS.md` asks for Haskell for new code and tests, and for record fields without a type
prefix, such as `idleWait` and not `pacingIdleWait`.


## Plan of Work

### Milestone 1: a child found before its input waits for it

This milestone removes the crash described above, so that the faster loop of M3 cannot make
turns slower. At its end, a child of each affected family that is run before its parent has
written its input returns `Suspended`, and continues on the pass after the input lands.

In `runDriver` in `shikigami-core/src/Shikigami/Execution/Driver.hs`, read the input like
this. When the seed or the caller supplies it, record it with `step` exactly as today. When
neither does, wait for it:

```haskell
start <- case seed.start <|> initial of
  Just known -> step (StepName "ingest-execution") (pure known)
  -- A child can be discovered between spawn and input publication. Absence
  -- suspends without failing; the parent's append resolves this exact label.
  Nothing -> awaitStep (StepName "ingest-execution") (pure ())
```

Then go through the other families in the registry. Three throw on a missing input in the
same way: `ingest-approval` in `shikigami-core/src/Shikigami/Agent/Approval/Workflow.hs`,
`ingest-session` in `shikigami-core/src/Shikigami/WorkerSession/Workflow.hs` and
`ingest-adaptive` in `shikigami-core/src/Shikigami/Coordination/Workflow.hs`. The rest
start with `ingest-coding-agent-step`, `ingest-declared-tool-step`, `ingest-job` for a
delegated agent run, and `ingest-start`. For each family, find where its parent or producer
writes the input and whether that is committed before, with or after the write that makes
the instance discoverable. A family whose input is committed first or in the same
transaction, or supplied by the caller that runs it, needs no change. A family whose input
lands afterwards gets the same change as the driver. Record what was found for each family
in Surprises & Discoveries.

Check the callers that run these bodies directly, such as
`shikigami-core/src/Shikigami/Execution/Foreground.hs`. They already handle a `Suspended`
outcome, because the bodies suspend on other waits. Confirm that none of them relied on the
exception.

Add tests to `shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs`, which
already drives the real driver against a fresh database with a scripted executor. The first
runs `Driver.workerExecutionWorkflow executor Nothing` for an execution whose
`ingest-execution` record has not been written and expects `Suspended`, where the old body
throws. It then appends the record with `appendJournalEntry`, as `requestExecution` does,
runs one `resumeWorkflowsOnce` pass with `Driver.executionRegistry`, and expects the pass to
report the instance as advanced. Add the same pair for each other family that changed, in
the spec that already covers that family.

Add a short section to `docs/workflow-versioning.md`, beside "Approval cleanup", that states
the rule: a body whose first input is written by another workflow waits for it with
`awaitStep` and never throws on its absence, because the instance can be discovered first.

Run `just keiro-gate cbcf67cb`. `cbcf67cb` is the commit this plan was written against. The
gate must report no finding, because nothing under `domain/` changed. If it reports one, or
the generated conformance test fails, stop: the premise that the declared shape is unchanged
is wrong, and that is a material deviation to raise with the user.

### Milestone 2: the pacing policy and its loop, tested without a database

This milestone adds the decision of when the next pass runs, as a pure function, and the
loop that follows it, with its waits passed in so that a test can record them. Nothing in
production calls it yet.

Create `shikigami-workers/src/Shikigami/Agent/Workflow/Resume/Pacing.hs` as the module
`Shikigami.Agent.Workflow.Resume.Pacing` and list it in
`shikigami-workers/shikigami-workers.cabal`. It holds the types below. Names may change
while implementing. What must hold is that the policy is a pure function, that the bounds
come from a checked constructor, and that the waits are parameters.

```haskell
-- | How the continuous resume loop spaces its passes. Durations are microseconds.
data ResumePacing = ResumePacing
  { idleWait :: !(PassGap "idle"),      -- longest wait when nothing is known to be runnable
    settleGap :: !(PassGap "settle"),   -- shortest gap before a pass that a notification asked for
    burstLimit :: !BurstLimit           -- back-to-back passes allowed before a full rest
  }

-- | Refuses an idle wait below 1, a negative settle gap, a settle gap above the
-- idle wait, and a burst limit below 1.
mkResumePacing :: Int -> Int -> Int -> Either Text ResumePacing

-- | One second, twenty milliseconds, sixty-four passes.
defaultResumePacing :: ResumePacing

data PassResult = PassAdvanced | PassQuiet | PassFailed

data NextPass
  = FollowUp          -- run again now: the last pass moved durable state
  | AwaitWork         -- settle, then wait for a notification or the idle wait
  | Rest !RestReason  -- wait the whole idle wait and ignore notifications

data RestReason = AfterFailure | BurstSpent

-- | The second argument is how many advancing passes have already run back to back.
nextPass :: ResumePacing -> Int -> PassResult -> (NextPass, Int)
```

`PassGap` is a newtype over `Int` with a phantom scope, like `BackoffMicros` in
`Resume.hs`, so that the two durations cannot be swapped. `nextPass` decides as follows. A
failed pass rests and clears the count. A quiet pass, one whose `advanced` is zero, awaits
work and clears the count. An advancing pass follows up and adds one to the count, unless
that reaches the burst limit, in which case it rests and clears the count.

The loop takes its waits and its reporting as arguments:

```haskell
data PassTrigger = Started | FollowedUp | Notified | FellBack | Rested

data PassReport = PassReport
  { trigger :: !PassTrigger,                    -- why this pass ran
    outcome :: !(Either Text ResumeSummary),    -- what it did, or why it failed
    next :: !NextPass                           -- what the loop does now
  }

data ResumeWaits m = ResumeWaits
  { pause :: Int -> m (),                       -- cannot be cut short
    awaitWake :: Int -> m Wake.WakeReason       -- returns early on a notification
  }

runResumeCycle :: (Monad m) => ResumePacing -> ResumeWaits m -> (PassReport -> m ()) -> m (Either Text ResumeSummary) -> m Void
```

After each pass the loop builds the report, hands it to the observer, and then acts on
`next`. `FollowUp` runs the next pass with no wait. `AwaitWork` pauses for the settle gap
and then calls `awaitWake` with the rest of the idle wait. The next pass is `Notified` or
`FellBack` according to what `awaitWake` returned. `Rest` pauses for the whole idle wait.
The loop never returns.

Add `shikigami-workers/test/Shikigami/Agent/Workflow/ResumePacingSpec.hs` under a test group
named `resume pacing`, and register it in `shikigami-workers/test/Main.hs` and the cabal
file. It needs no database. Run the loop in a monad that records each call to `pause` and
`awaitWake`, and that stops by throwing after a scripted list of pass results is used up,
which is how `SupervisionSpec.hs` tests `runResumeLoopWith`. The tests show that advancing
passes run with no wait between them; that a quiet pass pauses for the settle gap and then
waits for at most the rest of the idle wait; that a failed pass pauses for the whole idle
wait and does not call `awaitWake`; that the pass which reaches the burst limit is followed
by a full pause and the count starts again; and that `mkResumePacing` refuses each invalid
combination.

### Milestone 3: the worker runs the loop and reports it

This milestone replaces the fixed sleep in the worker. At its end a running
`shikigami-worker` follows work at once and wakes on notifications, and an operator can see
what the loop did.

In `runResumeWorker` in `shikigami-workers/src/Shikigami/Agent/Workflow/Resume.hs`, replace
the call to `runWorkflowResumeWorkerWith` with `runResumeCycle defaultResumePacing`, still
inside the one `runAppIO` and still inside `runResumeLoop defaultResumeRetry`, so that the
restart policy of ADR 0019 is untouched. The pieces are these.

The wake signal is `Wake.wakeSignalFromStore` applied to `env.appEnv.store`, or
`Wake.neverWake` when that is `Nothing`. Take it once, before the first pass, so that
notifications sent during a pass are kept for the wait after it.

The pass is `resumeWorkflowsOnce` with the same options as today,
`shikigamiWorkflowResumeOptionsWith env.capacity env.appEnv (durationTime runTimeout)` with
`logEvent` set to `logResumeEvent`. Catch a `StoreError` and any synchronous exception
around the pass, as Keiro's loop does, and turn each into `Left` with its text. Call
`logEvent (ResumePassFailed text)` for it, so that the `worker.resume.event` warning an
operator sees today for a failed pass is unchanged. An asynchronous exception must still
propagate.

The waits are `threadDelay` for `pause` and `waitForWake` for `awaitWake`.

The observer does two things. It adds one to a new counter for every pass. And it keeps a
small running total for the current run of advancing passes. When that run ends, it writes
one info line named `worker.resume.burst` with the fields `passes`, `advanced`,
`completed`, `failed`, `elapsed_ms`, `trigger` (what started the run: `start`,
`notification`, `fallback` or `rest`) and `end` (`settled`, `limit` or `failed`). A pass
that follows a quiet pass and is itself quiet writes nothing, so an idle worker stays
silent. When the burst limit ends a run, it also writes a warning named
`worker.resume.burst_limit` with `limit` and `rest_ms`, because a run that long means some
workflow advances on every pass without finishing.

Add the counter to `shikigami-core/src/Shikigami/Telemetry/Metrics.hs` as
`shikigami.resume.passes`, with a recording function
`recordResumePass :: (MonadIO m) => ShikigamiMetrics -> Text -> Text -> m ()`. Its two
attributes are closed sets: `outcome` is `advanced`, `quiet` or `failed`, and `trigger` is
`start`, `follow_up`, `notification`, `fallback` or `rest`. An operator reads it to learn
whether notifications arrive: if the passes that advance are mostly triggered by
`fallback`, the listener is not delivering and turns are waiting up to a second again.
Update `shikigami-workers/test/Shikigami/TelemetrySpec.hs` if it lists the instruments.

Update the comments that describe the old loop: the section "Why this loop has no
heartbeat" in `Resume.hs`, the note above the heartbeat registry in
`shikigami-workers/src/Shikigami/Workers/Command/Worker.hs`, and the remark about one-second
loops above `loopStaleAfter` in `shikigami-workers/src/Shikigami/Health/Worker.hs`. The
resume loop stays out of the heartbeat registry, for the reason in the Decision Log.
`runBoundedResumeWorker`, which serves `shikigami-worker --resume-passes`, does not change.

Add `shikigami-workers/test/Shikigami/ResumeChainSpec.hs` under a test group named `resume
chain`, registered like the others. It uses a fresh database from
`withShikigamiFreshDatabase`, as `shikigami-workers/test/Shikigami/TimerRecoverySpec.hs`
does, and a registry of two small workflows written in the test: a parent that spawns a
child and awaits it, in the way `requestExecution` does, and a child that ends its
generation four times with `continueAsNew` and then completes. That is five child passes
and one parent pass, the shape of a skill turn. The first test runs `runResumeCycle` with
`Wake.neverWake`, an idle wait of five seconds and the real `resumeWorkflowsOnce`, and
asserts that the parent completes within two seconds of the first pass. With no
notifications, finishing sooner than one idle wait proves that the passes followed each
other. The second test uses `Wake.wakeSignalFromStore` and an idle wait of thirty seconds.
It parks a workflow on an awakeable, lets the loop go idle, signals the awakeable from
outside, and asserts that the workflow completes within two seconds. That proves that a
notification ends the wait. Each test cancels the loop when its assertion is done.

### Milestone 4: a live turn, the record, and the close of FRIC-173

This milestone shows the change on a real worker and writes down what a later reader needs.

Run one skill turn on a local `shikigami-worker` built from this branch, against a
disposable database, and read the times of its journal. Any agent whose behavior is a skill
that takes the durable path will do, which is one whose run journals
`admit-skill-execution`. Measure with a model that answers at once, so that everything the
turn takes is overhead: the loopback model in `tests/objective-tracking/model.py` serves the
OpenAI Responses API at `/v1/responses`, expects the header `Authorization: Bearer
fixture-openai-key`, and answers a request that names no scenario with one final message.
The worker reaches it through the setting `behavior.base_url`.
`tests/objective-tracking/run.sh` and `continuity.py` beside it show a working set of
flags, a disposable PostgreSQL and the cleanup. Concrete Steps gives the commands to read
the journal.

A second turn with a real model is welcome and not required, because the gaps this plan
removes do not depend on how long the model takes. Do not ask the user for an API key for
it. Baikai's CLI provider (`claudeCliProvider`) runs under the login of the vendor's own
command-line tool. `shikigami-worker` refuses CLI providers, so put a small
OpenAI-compatible endpoint on localhost around that provider and point `behavior.base_url`
at it.

Write `docs/evidence/plan-181/skill-turn.md` with the commit, the agent and model used, the
times of the execution child's `advance-execution` records before and after, the
`worker.resume.burst` lines of the turn, and the size of the wait that remains for the
operation job on the run queue.

Write `docs/adr/0159-the-resume-loop-follows-work-and-wakes-on-store-notifications.md` in
the form of the other records in `docs/adr/` (title, date, status, context, decision,
alternatives rejected, consequences, references), and add it to `docs/adr/README.md` if
that file lists the records. It records the loop's three bounds and why they exist, why the
loop is Shikigami's and not Keiro's push runner, why the execution's phases were left
alone, the rule from M1 that a child waits for its input, and why the loop has no
heartbeat. Add a paragraph to `docs/operations/durable-execution.md` that names the two log
events and the counter and says what each tells an operator. In
`docs/workflow-versioning.md`, correct the paragraph under "Runtime maintenance after the
first-release baseline" that says the continuous runner is Keiro's and has no success
summary.

FRIC-173 was marked `promoted` to this plan when the plan was written. Mark it resolved:

```bash
bun agents/skills/exec-plan/record-friction.ts update --id FRIC-173 --status resolved \
  --resolution "The resume loop runs its next pass at once after one that advanced and wakes on store notifications (plan 181)." \
  --change "Resolved by plan 181; the measured overhead is in docs/evidence/plan-181/skill-turn.md." \
  --model <your-model-id> --harness <name>
```


## Concrete Steps

All commands run from the repository root, inside the project's Nix shell, with the
development PostgreSQL running. The test suites create and drop their own databases through
`Shikigami.Migrations.TestSupport`.

Before M1, confirm the starting point and that the schema submodule is present:

```bash
git log --oneline -1
git submodule update --init
```

For M1:

```bash
cabal build shikigami-core
cabal test shikigami-core-postgres-test --test-show-details=direct --test-options='-p "/before its input/"'
just keiro-gate cbcf67cb
```

Name the new tests so that the pattern selects them, for example "an execution found before
its input waits for it". The gate should end without a `BREAKING` or `CHANGED` line.

For M2:

```bash
cabal build shikigami-workers
cabal test shikigami-workers-test --test-show-details=direct --test-options='-p "resume pacing"'
```

For M3:

```bash
cabal test shikigami-workers-test --test-show-details=direct --test-options='-p "resume chain"'
cabal test shikigami-workers-test --test-show-details=direct --test-options='-p "/resume/ || /Telemetry/ || /Supervision/"'
```

The expected end of each test run is a line of this form:

```text
All N tests passed (0.00s)
```

For M4, once the turn has run, find the execution child and print its generations. The
admin tool is built with `cabal build exe:shikigami-admin`; `cabal list-bin
exe:shikigami-admin` prints its path.

```bash
ADMIN="$(cabal list-bin exe:shikigami-admin)"
"$ADMIN" wf show shikigami.agent-run <run-workflow-id>
for g in 0 1 2 3 4; do "$ADMIN" wf journal shikigami.execution <child-id> --generation "$g"; done
```

`wf show` lists the run's children, and the execution child is the one named
`shikigami.execution`. For a conversation, use `shikigami.conversation` and its workflow id
in the first command. Compare the recorded time of `advance-execution` in each generation.
If the output does not print times, use the timestamps of the worker's `worker.resume.burst`
lines for the same turn.

Before the plan is closed, run the full checks the repository asks for when a durable
identity or a public surface could have moved:

```bash
just keiro-gate cbcf67cb
just api-baseline
cabal test shikigami-workers-test shikigami-core-postgres-test
```


## Validation and Acceptance

M1 is accepted when a test runs each changed body before its input exists and gets
`Suspended`, the same test then writes the input and sees one resume pass advance the
instance, and `just keiro-gate cbcf67cb` reports no finding. Before the change the first
half of that test fails with the exception `execution resumed without its admitted start`,
or the matching message of the other family.

M2 is accepted when the `resume pacing` tests pass. They must fail if `nextPass` asks for
any wait after an advancing pass below the limit, if a failed pass can be woken by a
notification, or if the burst limit is ignored.

M3 is accepted when the `resume chain` tests pass: the six-pass chain completes in under
two seconds with a five-second idle wait and no notifications, and the parked workflow
completes within two seconds of its signal with a thirty-second idle wait. Under the old
loop the first would take at least five passes times the wait. The existing supervision and
telemetry tests still pass.

M4 is accepted when the journal of one live skill turn shows that every gap between
consecutive `advance-execution` records, other than the one that spans the operation job,
is under 250 milliseconds, and that the time from the child's first `advance-execution`
record to the parent's next recorded step is under 1.5 seconds with a model that answers at
once. One second of that allowance is the run queue's poll, which this plan does not
change. Before the change those figures were about one second for each gap and 5.5 seconds
in all. The worker's log for that turn must hold `worker.resume.burst` lines whose `passes`
add up to the passes the turn needed, and no `worker.resume.burst_limit` line.

A two-agent exchange through Danwa, as in plan 178, would show one hop falling from 7.1
seconds to about 3. It needs Danwa and a Kafka broker and is not required here. If that
setup is at hand, add its numbers to the evidence file.


## Idempotence and Recovery

Every step can be repeated. The tests make their own databases and remove them. The live
turn uses a disposable database and loopback ports, and nothing it creates should outlive
it: stop each process by the PID that was saved when it was started, never by name, and
drop the database afterwards.

There is no migration and no change to stored data. Reverting the commits of M2 and M3
restores the one-second loop. The change of M1 should stay even then, because it only
removes a crash.

A deploy needs no ordering. An older and a newer worker can run against the same database:
each instance is leased by one of them at a time, and a child that an older worker finds
before its input still crashes once and is retried, as it is today.

If a milestone's test fails after real diagnosis, record what was found in Surprises &
Discoveries and continue with a milestone that does not depend on it. M2 does not depend on
M1. M3 must not be merged to a deployed worker without M1, for the reason given under "A
hazard that a faster loop would make common".


## Interfaces and Dependencies

Keiro 0.29.0.0, as pinned in `cabal.project`, supplies everything used here: from
`Keiro.Workflow.Resume`, `resumeWorkflowsOnce`, `ResumeSummary` and
`ResumeLogEvent (ResumePassFailed)`; from `Keiro.Wake`, `WakeSignal`, `WakeReason`,
`wakeSignalFromStore` and `neverWake`; from `Keiro.Workflow`, `awaitStep` and
`appendJournalEntry`. No dependency is added and no bound moves.

`Shikigami.Agent.Workflow.Resume.Pacing` in `shikigami-workers` is new and exports
`ResumePacing`, `mkResumePacing`, `defaultResumePacing`, `PassResult`, `NextPass`,
`RestReason`, `nextPass`, `PassTrigger`, `PassReport`, `ResumeWaits` and `runResumeCycle`,
as sketched in Milestone 2. `Shikigami.Agent.Workflow.Resume` keeps its exports.
`runResumeWorker` keeps its type, `WorkerEnv -> IO ()`.

`Shikigami.Telemetry.Metrics` in `shikigami-core` gains the field `resumePasses` on
`ShikigamiMetrics` and the function `recordResumePass`. The instrument is
`shikigami.resume.passes`.

The log events `worker.resume.burst` and `worker.resume.burst_limit` are new. The events
`worker.resume.started`, `worker.resume.failed`, `worker.resume.exhausted`,
`worker.resume.event` and `worker.resume.pass` keep their names and meaning.

No workflow name, workflow id, step label, journaled type, patch id, queue, migration,
command-line option or setting changes.
