---
id: 183
slug: run-queued-agents-on-the-operator-s-claude-code-or-codex-login
title: "Run queued agents on the operator's Claude Code or Codex login"
kind: exec-plan
created_at: 2026-12-31T04:30:39Z
intention: "intention_01mb55rr31e78bpcecfnzdaeh8"
provenance:
  created_by:
    model: "claude-opus-5-6"
    harness: "claude-code"
    at: 2026-12-31T04:30:39Z
  revisions:
    - model: "claude-opus-5-6"
      harness: "claude-code"
      at: 2026-12-31T04:34:38Z
      mode: "implement"
      note: "Implementation of all milestones"
---

# Run queued agents on the operator's Claude Code or Codex login

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).
Implement this plan from its first milestone to its last without stopping for confirmation
between milestones. Pause only for something that needs the user's judgment, such as a
material deviation from this plan.


## Purpose / Big Picture

An operator who is logged in to Claude Code or Codex can already use that login as an agent's
model, with no API key, when they start one run by hand with `shikigami agent run`. The worker
refuses it. So an agent that answers mentions in a chat thread, or runs from the queue, needs an
API key even on the operator's own machine.

After this plan the operator starts the worker under the `local-operator` tier and names the
login as the model:

```bash
shikigami-danwa-worker --set trust.tier=local-operator \
  --set behavior.provider=claude-code --set behavior.model=sonnet \
  --set authorization.actions.mode=danwa-grants
```

Every queued run and every conversation turn that uses a skill is then answered by the `claude`
command line under that login. Someone sees it by mentioning an agent in a Danwa thread with no
API key set anywhere: the answer arrives, and the worker's log holds
`behavior.cli_session.started` and `behavior.cli_session.ended` with the run they served. Any
other tier still refuses to start, and says which setting to change.

A worker lives for days and serves many conversations, so three things must hold that a single
run never needed. A call that hangs is ended and tried once more, and does not hold up the
worker for an hour. A turn that is cancelled leaves no `claude` process behind. The number of
command-line processes has a limit.


## Progress

- [x] (2026-12-30) M1. The bridge that turns a vendor command line into a model is safe to share among many
  runs in one long-lived process. Accepted when the new `cli session` cases pass in
  `shikigami-core-test`, and each fails without its change.
- [x] (2026-12-30) M2. A `local-operator` worker answers a queued skill through a vendor command line, and
  every other tier refuses at start. Accepted when the new `danwa-distribution-test` cases pass
  against a stand-in `claude`.
- [x] (2026-12-30) M3. Two agents hold a conversation in Danwa on the operator's real Claude Code login, with
  no API key and no helper process. Accepted when the transcript, the guides and the ADR are
  published.


## Surprises & Discoveries

- The five gaps read from the bridge were real. Each new case in `CliSessionSpec` was checked by
  undoing its change once: the case then failed, and passed again with the change restored.
- The reaper decided that a session was idle and ended it in two steps, so a tool result arriving
  between them could be delivered to a session about to be killed. Deciding and claiming are now
  one transaction.
- `claude auth status` exits 0 with a login and 1 without one, and works in the cleared
  environment a session gets. The check sits in the bridge's opening, beside the one for Codex,
  and not in `openSessionProvider`, so the core suite covers it with its fake command line.
- `just keiro-gate` reports the generated layer as out of date while any file under
  `shikigami-core/src` has an uncommitted change. Commit first, then run it.
- SIGTERM does not end a turn at once. The queue library gives work in progress up to 30 seconds,
  and only then does the bridge end the session. A service manager needs to allow for that, so
  the guide says 45 seconds.
- An interrupted turn was answered 6 minutes and 23 seconds after its attempt began: the
  330-second lease, and 53 seconds more until the turn ran.


## Decision Log

- Decision: Reuse the session bridge of
  [ADR 0140](../adr/0140-cli-sessions-are-turn-mapped-model-providers-behind-a-per-run-mcp-bridge.md),
  one for each worker process. Do not admit Baikai's batch providers (`claude-cli`,
  `codex-cli`).
  Rationale: The bridge gives the model Shikigami's tools and keeps every action under the
  run's authority. A batch provider is text in and text out, so an agent with tools could not
  use it. The bridge already finds the session for a turn by the ids of the tool calls being
  answered, so many runs can share one bridge without a new lookup.
  Date: 2026-12-30
- Decision: Only the `local-operator` tier may use it. `contained` and `multi-tenant` refuse at
  start.
  Rationale: The user approved this scope on 2026-12-30. ADR 0140 kept command lines out of
  workers because a worker serves many runs on a shared host, while a login belongs to one
  person. Under `local-operator` the host, the login and the declarations belong to the same
  person. [ADR 0126](../adr/0126-coding-agents-are-durable-workers-and-batch-qualification-is-tier-scoped.md)
  already lets a worker run that person's coding agents for the same reason.
  Date: 2026-12-30
- Decision: One setting bounds a turn, `behavior.options.timeout_ms`, which already means "whole-call
  deadline" for the HTTP providers. In a worker it defaults to `worker.run_timeout_seconds` minus
  30 seconds, which is 270 seconds, and a larger value is refused at start. A session that has
  said nothing after half of that is ended, and the turn starts again once from the
  conversation so far.
  Rationale: On 2026-12-30, 2 of 13 `claude` calls hung until they were ended after 30 seconds,
  another ran for almost two minutes, and each retry answered. A second start is safe: the
  command line has no tools of its own, so a session that yielded nothing has done nothing. Half
  leaves the second start as much time as the first. The margin lets the bridge end the turn
  and report why before the worker's own timeout cancels it.
  Date: 2026-12-30
- Decision: Limit live sessions to the larger of 8 and the worker's execution capacity. At the
  limit, a new session ends the one that has waited longest for a tool result.
  Rationale: A session stays alive while its tool call runs, and a call can wait for an
  approval. Without a limit, waiting runs collect processes. A session that was ended loses no
  work: its next turn starts again from the conversation so far, which is how a lost session is
  already recovered. A session that is answering is never ended this way, and there are at most
  as many of those as the execution capacity. It is not an operator setting until someone needs
  to change it.
  Date: 2026-12-30
- Decision: In a worker, session events go to the log and a counter, each with its run. They are
  not added to the action record.
  Rationale: `shikigami agent run` adds them because it serves one run and knows its principal
  and agent. A shared bridge knows only the run id that the model call carries. The log joins to
  the run by that id, and every model attempt is already stored with the execution.
  Date: 2026-12-30


## Outcomes & Retrospective

Completed on 2026-12-30. A `local-operator` worker answers queued skills and chat mentions through
the operator's Claude Code or Codex login, with no API key and no helper process. Every other
tier refuses at start. [The live run](../evidence/plan-183/cli-login-worker.md) shows two agents
finishing an exchange in Danwa on each of the two logins.

The turn bound and the restart proved necessary in the first exchange: one Claude Code session
hung, was replaced after 135 seconds, and the turn still succeeded
([FRIC-174](../friction-log/174-claude-code-print-mode-sometimes-hangs-without-sending-anything.md)). At the default that is a long wait for a
chat. The guide says how to shorten it.

Not shown with a real command line: a session that waits for a tool result, is displaced or is
idle, because the two agents use no tools. The fake command line covers those cases.

`shikigami-workers-test` still has the two failures of FRIC-137, and four cases that pass alone
but failed in the full run beside other suites. All six failed the same way before this plan.

[ADR 0159](../adr/0159-a-local-operator-worker-shares-one-cli-session-bridge-among-its-runs.md)
records the scope and the bounds.


## Context and Orientation

Paths are relative to the repository root.

### Terms

A **skill** is an agent behavior in which a model follows written instructions. The **worker**
(`shikigami-worker`, or a distribution's own such as `shikigami-danwa-worker`) takes runs from a
queue and answers them. All workers start through `runWorkerCmdWith` in
`shikigami-workers/src/Shikigami/Workers/Command/Worker.hs`.

The **trust tier** (`trust.tier`) says whose authority decides what a run does. `contained` is
the default. `multi-tenant` serves many people. `local-operator` means one person runs their own
agents on their own machine. In a worker, `local-operator` today changes only how coding agents
run; other agents keep the authority that `authorization.actions.mode` names.

A **CLI session** is one `claude -p` or `codex exec` process used as a model. The **bridge**
(`shikigami-core/local-host/Shikigami/Behavior/CliSession/Bridge.hs`) starts these processes
and answers model calls with them. It is an ordinary provider of Baikai, the library through
which Shikigami calls every model. When the command line asks for a tool, the model call ends
with that request, Shikigami runs the tool, and the next model call hands the result back to the
same process. The bridge starts each process in an empty directory, in its own process group,
with a cleared environment and with the vendor's own tools, settings and extensions switched
off. A **relay**, `shikigami-local mcp-bridge`, carries the tool requests from the command line
to the bridge.

The **executor** (`shikigami-core/src/Shikigami/Execution/Executor.hs`) makes each model call of
a queued run, outside the workflow. It cancels a call after `worker.run_timeout_seconds`,
300 by default. `worker.capacity` sets how many calls one worker makes at once, 1 by default
([durable execution](../operations/durable-execution.md)).

### What happens today

`behavior.provider=claude-code` resolves to `UseCliSession spec` in
`shikigami-core/src/Shikigami/App/Config.hs`. `newBehaviorEnvFor` in
`shikigami-core/src/Shikigami/Behavior/Provider.hs` then builds an environment whose model has
the API tag `shikigami.cli-session/1`, and leaves the provider for the process to install.

`openRunProvider` in `shikigami-agent/src/Shikigami/Agent/CliSession.hs` installs it for
`shikigami agent run`: it checks the tier, finds the relay, opens the bridge, registers it with
Baikai's global registry and returns an action that ends its sessions. `runWorkerCmdWith` instead
exits with "refusing to start" before it does anything else. `shikigami-workers` does not depend
on `shikigami-agent`, but both depend on `shikigami-core:local-host`, where the bridge lives.

### What is not safe to share yet

Reading the bridge for this plan showed these. M1 confirms each with a test before changing it.

- **A cancelled turn leaks its process.** `awaitTurn` marks the session busy, waits, and clears
  the mark when it returns. The executor's timeout is an asynchronous exception, which skips
  that. The session stays busy, so `reaper`, which ends idle sessions, passes over it until the
  60-minute lifetime. In `shikigami agent run` the process exits soon after and hides this.
- **A turn has no deadline of its own.** `awaitTurn` uses the call's `timeoutMs` or else the
  60-minute lifetime. For a command line `behavior.options.timeout_ms` is not read, and a run without a
  resource budget sets none. So the executor's timeout above is what ends a hung call.
- **Nothing limits how many sessions are alive.** A session that waits for a tool result lives
  for up to 15 idle minutes.
- **Events do not say which run they belong to.** `SessionEvent` carries only the session's id.
- **Release ends sessions one after another,** and each may take five seconds.

### Decisions that apply

- [ADR 0140](../adr/0140-cli-sessions-are-turn-mapped-model-providers-behind-a-per-run-mcp-bridge.md)
  defines the bridge and refuses it in workers. M3 amends that refusal. Everything else in it
  stays: confinement, no vendor credential, no resuming of a vendor session.
- [ADR 0126](../adr/0126-coding-agents-are-durable-workers-and-batch-qualification-is-tier-scoped.md)
  is the precedent for work that only a `local-operator` worker does.
- [ADR 0040](../adr/0040-response-options-and-foreground-launches-have-separate-authority.md)
  keeps batch command lines out of background work. This plan does not change that.
- [ADR 0125](../adr/0125-host-process-adapters-live-in-a-public-local-host-sublibrary.md) puts
  code that starts host processes in `shikigami-core:local-host`.
- [ADR 0060](../adr/0060-safe-recovery-spends-new-attempts-and-retains-independent-receipts.md)
  allows a model call to be repeated, because it only observes.

No workflow body changes, so `docs/workflow-versioning.md` asks for nothing here. `AGENTS.md`
asks for Haskell for code and tests, and for record fields without a type prefix.

### Related plans

[Plan 182](182-tell-the-thread-and-the-operator-when-a-conversation-turn-fails.md) makes a
failed model call visible in the thread and the log. Until it is done, a turn whose command line
fails twice ends without a reply, and only this plan's session log line shows why.
[Plan 181](181-resume-a-workflow-as-soon-as-it-has-work-instead-of-once-a-second.md) shortens the
waits between a turn's steps. Neither is needed first. All three may edit
`shikigami-workers`, so commit or rebase before starting a milestone if another is in progress.


## Plan of Work

### Milestone 1: a bridge that many runs can share

At the end, one bridge can serve many runs for days. All production changes are in
`shikigami-core/local-host/Shikigami/Behavior/CliSession/Bridge.hs` and
`shikigami-core/src/Shikigami/Behavior/CliSession.hs`. No executable behaves differently yet,
except that `shikigami agent run` also honors `behavior.options.timeout_ms`.

Write the tests first, in `shikigami-core/test/Shikigami/CliSessionSpec.hs`. Its `withBridge`
runs the bridge against a scripted stand-in for `claude`, whose steps are described at the top of
`shikigami-core/test/Shikigami/CliSessionFixture.hs`. Use short bounds. Wait for the
`SessionEnded` event and not for `liveSessions` to be empty, because the bridge forgets a session
before it reports its end
([FRIC-156](../friction-log/156-cli-session-tests-flake-and-once-hung-the-core-suite.md)).

**A cancelled turn ends its session.** When an exception leaves `awaitTurn`, end the session with
the new reason `Cancelled` and rethrow. The end must run masked. The case cancels a turn while
the script sleeps, then expects one `SessionEnded _ _ Cancelled _`, no live process group and no
session directory.

**A silent session is started again once.** Add the bounds to `BridgeSettings`:

```haskell
    -- | The longest one turn may take, across both of its starts. The call's
    -- own @timeoutMs@ still applies when it is shorter.
    turnSeconds :: !Int,
    -- | A session that has sent nothing in this turn for this long is ended,
    -- and the turn starts once more from the context.
    silentSeconds :: !Int,
    -- | Live sessions at once; see 'Displaced'.
    sessionLimit :: !Int,
```

`defaultBridgeSettings` keeps today's behavior for a foreground run: `turnSeconds` and
`silentSeconds` equal `sessionSeconds`, and `sessionLimit` is 8. In `completeTurn`, wait for the
first signal until the earlier of the silent bound and the turn's deadline. When only the silent
bound has passed and this turn has not started again yet, end the session as `Silent`, call
`startSession` with the same context, and wait until the turn's deadline. A `Said`, `Arrived` or
`Concluded` signal means the session is not silent, and from then on only the deadline applies. A
session that reports its own end is not started again: that failure has a cause the vendor gave.
Two cases: a script whose first session sleeps and whose second answers gives the answer, with
`Silent` and then `Finished`; and two sleeping sessions give an error at the turn's deadline, with
`Silent` and then `DeadlinePassed`, and no third start.

**Sessions are limited.** Before a start would pass `sessionLimit`, end the session that is not
busy and has the oldest `lastActive`, with the new reason `Displaced`. If all are busy, start
anyway. Choose and remove the session in one STM transaction, so two starts cannot pick the same
one. The case uses a limit of 1: run A yields a tool call, run B starts and answers, and A's next
turn, carrying the tool's result, starts from the conversation so far and answers.

**Events name their run.** Give `SessionStarted`, `SessionRestarted`, `TurnYielded` and
`SessionEnded` a `Maybe Text` run id, and log it as `run_id`. Take it from the call's
`Options.evidence`, whose `runId` Shikigami sets on every executed call (`configureEvidenceCall`).
A session keeps the run id of the call that started it. Add the session's age in seconds to
`SessionEnded` and its log line.

**Release ends sessions together.** End all held sessions concurrently.

**The setting.** Add `turnDeadline :: !(Maybe Int)`, in milliseconds, to `CliSessionSpec`, read
from the existing `behavior.options.timeout_ms` in the command-line branch of `behaviorProviderConfig` in
`shikigami-core/src/Shikigami/App/Config.hs`. Reuse that key's description and its range, and
declare it once: `responseOptionsConfig` already declares it for the HTTP branches, and Settei
must not see two different declarations of one key.

Prove each case by undoing its change once and watching the case fail. Record that in Progress.

### Milestone 2: the worker uses it

At the end, a worker under `local-operator` answers a queued skill through a command line.

Move `Shikigami.Agent.CliSession` from `shikigami-agent` to
`shikigami-core/local-host/Shikigami/Behavior/CliSession/Host.hs`, so that both executables use
one composition. Split what differs between them:

```haskell
-- | Whether a tier may use a vendor login as its model, or why not.
admitCliSession :: TrustTier -> CliSessionSpec -> Either Text ()

-- | Check the vendor's login, find the relay, open a bridge and register it
-- as the process's provider. The result ends every session it started.
openSessionProvider ::
  (BridgeSettings -> BridgeSettings) ->
  (SessionEvent -> IO ()) ->
  CliSessionSpec ->
  IO (Either Text (SessionBridge, IO ()))
```

`openRunProvider` keeps its signature and its record entries and calls these. Keep it in
`shikigami-agent`, because the record entries belong to a single run.

`openSessionProvider` also checks the login, because a worker that starts without one would fail
every turn. For Claude Code run `claude auth status` and for Codex keep the bridge's check for
`auth.json`. Run it with the environment a session would get, a 15-second limit, and discard its
output, which can name an account. A non-zero exit refuses with "claude is not logged in; run:
claude auth login".

In `Worker.hs`, replace the refusal:

- `workerTierAdmission` also applies `admitCliSession`. It stays a pure function, so
  `shikigami-workers/test/Shikigami/Workers/CommandSpec.hs` covers all three tiers with both
  vendors. The refusal reads: `shikigami-worker: refusing to start; behavior.provider=claude-code
  runs only under the local-operator tier (this worker is contained); set
  trust.tier=local-operator on your own machine, or use an HTTP provider`.
- The turn's bound is `behavior.options.timeout_ms`, or `worker.run_timeout_seconds` minus 30 seconds.
  Refuse to start when it is above that, or when the run timeout leaves less than 30 seconds,
  naming both settings. The executor caps its timeout at 3500 seconds, so use the smaller of
  3500 and the run timeout. `silentSeconds` is half the bound. Compute both in one pure function
  with a unit test.
- `sessionLimit` is the larger of 8 and `config.capacity.execution`.
- Open the provider with a bracket around everything that follows `verifyShikigamiMigrations`, so
  that a stop signal, a failed loop and a failed start all end the sessions. The stop signal
  reaches the main thread as an exception (`withGracefulShutdown`), so a bracket is enough.
- Log `worker.cli_session.enabled` with the vendor, its version, the model, the two bounds and
  the session limit.

Count each ended session in `shikigami-core/src/Shikigami/Telemetry/Metrics.hs` as
`shikigami.cli_session.ended`, with the attributes `vendor` and `reason`. `renderSessionEnd` puts
an exit code in its text, so give the metric a closed set of words of its own, with `exited` for
every code.

Test the shipped worker in `packs/danwa-distribution/test/Main.hs`, which already runs
`shikigami-danwa-worker` against a fresh database. The test writes a small shell script to a
temporary directory and names it with `behavior.executable`. The script answers `--version` and
`auth status`, and otherwise reads its input and prints two lines: an `init` event with no tools
and a `result` event with a fixed text. The cases:

1. Under `contained` the worker exits with an error and the refusal above.
2. Under `local-operator` a queued run of a skill with no outputs completes with the script's
   text, and the log holds `behavior.cli_session.started` and `behavior.cli_session.ended` with
   that run's id. Then the worker is stopped with SIGTERM, and no session directory of its bridge
   is left.
3. A script whose `auth status` fails makes the worker refuse, and the refusal does not contain
   what the script printed.

The test needs the relay to exist but never starts it: point `SHIKIGAMI_LOCAL` at the same
script. Stop the worker by the process handle the test holds.

### Milestone 3: a real conversation, and the documents

At the end, the feature has been used for real and is documented.

Follow `docs/user/danwa-agents.md` from an empty database, with the two agents in
`packs/danwa-distribution/agents/peers`, a Kafka topic of this plan's own, and a disposable Danwa
in standalone mode. Unset `OPENAI_API_KEY` and `ANTHROPIC_API_KEY`. Build `shikigami-local` and
set `SHIKIGAMI_LOCAL` to it. Start the worker with the command under Purpose, plus
`SHIKIGAMI_WORKER_CAPACITY='{"execution":2,"advances":2}'`. Then:

1. Mention `planner` with a question that depends on a fact nobody has stated, such as "Plan how
   we raise the Haskell library foo to the newest GHC that its dependency text-icu supports. We
   do not know which GHC that is." Expect it to ask `researcher`, and the exchange to end by
   itself.
2. Mention both agents in two other threads at the same time, and expect both to be answered.
3. While a turn is running, stop the worker with SIGTERM. Expect no `claude` process that the
   worker started to remain, and the turn to be answered after the worker starts again. If
   the stopped worker could not record the interrupted attempt, this takes until that attempt's
   lease expires, about five and a half minutes.
4. Repeat the first step with `behavior.provider=codex` if `codex login status` succeeds.

Write `docs/evidence/plan-183/cli-login-worker.md` with the times, the models, every session's
end reason and how many sessions were silent. Put no account detail in it. Then delete the topic,
the databases and every process this run started.

Documents:

- `docs/user/local-operator.md`: a worker section beside "Queued coding agents in a worker", with
  the command, the two bounds, the session limit, the relay, and what a service manager must
  provide (`HOME`, `PATH` and the account that is logged in). State two consequences plainly.
  Everyone who can queue a run or mention an agent uses the operator's login and its usage
  limits. And the vendor's terms for such use are the operator's to check. Correct the two
  sentences that say the worker refuses.
- `docs/user/danwa-agents.md`: the command-line login as the first choice for a model on one's
  own machine. `docs/user/cli.md` and `docs/operations/configuration.md`: `behavior.provider`,
  `behavior.options.timeout_ms` and `behavior.executable`.
- `docs/capabilities/cli-session-model-providers.md`: the packages, the evidence and the limit
  that names the worker.
- A new ADR that amends ADR 0140's tier scope and records the bounds of a shared bridge, with a
  note in ADR 0140 that points to it.


## Concrete Steps

Run everything from the repository root inside `nix develop`. PostgreSQL must be running.

```bash
cabal build shikigami-core shikigami-workers shikigami-agent danwa-distribution
cabal test shikigami-core-test
cabal test shikigami-workers-test
cabal test danwa-distribution-test
cabal test shikigami-agent-test
```

`shikigami-core-test` prints the `cli session` group, with the new cases among it. When other
work loads the machine, a few workspace cases of `shikigami-workers-test` can fail and pass alone,
and two inspection cases fail for a known reason
([FRIC-137](../friction-log/137-the-worker-inspection-tests-hang-before-their-listener-starts-also-at-head.md)). Compare with a run at the starting commit before treating a
failure as new.

Module moves and new settings change recorded surfaces. After committing:

```bash
just api-baseline
just keiro-gate
just user-docs-validate
just capabilities-validate
```

`just api-baseline` names a surface that changed on purpose. Pin it with
`just api-baseline-pin <surface>`, read the difference and commit it.

Commits follow Conventional Commits, go to the current branch, and end with:

```text
ExecPlan: docs/plans/183-run-queued-agents-on-the-operator-s-claude-code-or-codex-login.md
Intention: intention_01mb55rr31e78bpcecfnzdaeh8
```


## Validation and Acceptance

The change is accepted when a person mentions an agent in Danwa, no API key is set, and the
agent's answer appears in the thread with a matching pair of session log lines. The same command
without `trust.tier=local-operator` must exit at once and name that setting.

The bounds are accepted through behavior and not only settings. A stand-in that never answers
must cost one turn at most its bound, must be started twice and no more, and must leave no process.
A run that is cancelled in the middle of a model call must leave no process either. With more
waiting runs than the session limit, the number of live sessions must stay at the limit and
every run must still finish.

`shikigami agent run` with `behavior.provider=claude-code` must behave as before. The gated probe
in `shikigami-core-test` drives the real command line and must pass:

```bash
SHIKIGAMI_CLI_PROBE=1 cabal test shikigami-core-test
```


## Idempotence and Recovery

There is no migration and no new stored format, so every step can be repeated and the change can
be reverted by deploying the earlier build. A run that was admitted with this provider is pinned
to it. After a change of provider such a run is refused as an unavailable binding, as it is today
when any provider changes, so let queued runs finish first.

A worker that is killed cannot end its sessions. The next bridge that opens in the same directory
does: `sweepAbandoned` ends the process groups that a dead process recorded. Two workers on one
machine are safe, because each has its own directory and the sweep leaves live owners alone. If
they share a queue, a turn may reach the worker that does not hold its session. That worker
starts one from the conversation so far, and the other session ends when it goes idle.

In the live run, stop processes by the ids that were saved when they were started, and never by
name: the operator's own `claude` sessions run on the same machine.


## Interfaces and Dependencies

No new package is needed. At the end these exist:

- `Shikigami.Behavior.CliSession.Host` in `shikigami-core:local-host`, with `admitCliSession`,
  `openSessionProvider` and `locateRelay`.
- `BridgeSettings` with `turnSeconds`, `silentSeconds` and `sessionLimit`; `SessionEnd` with
  `Cancelled`, `Silent` and `Displaced`; and `SessionEvent` with the run id.
- `CliSessionSpec` with `turnDeadline`.
- `Shikigami.Agent.CliSession` in `shikigami-agent`, with `openRunProvider` as it is now.
- The metric `shikigami.cli_session.ended`, and the log line `worker.cli_session.enabled`.

A command line still refuses a response format, a temperature, a thinking level, top-p, a seed
and stop sequences. A typed program that asks for JSON output therefore fails under it, as it
does today in `shikigami agent run`. Changing that is out of scope, and so are Baikai's batch
providers and any tier other than `local-operator`.
