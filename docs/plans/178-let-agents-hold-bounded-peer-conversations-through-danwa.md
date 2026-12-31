---
id: 178
slug: let-agents-hold-bounded-peer-conversations-through-danwa
title: "Let agents hold bounded peer conversations through Danwa"
kind: exec-plan
created_at: 2026-12-30T16:57:20Z
intention: "intention_01mb3y4ymheeva8fwnq3r6k1fc"
master_plan: "docs/masterplans/32-let-agents-hold-peer-conversations-through-danwa-without-kikan.md"
provenance:
  created_by:
    model: "claude-opus-5-6"
    harness: "claude-code"
    at: 2026-12-30T16:57:20Z
  revisions:
    - model: "claude-opus-5-6"
      harness: "claude-code"
      at: 2026-12-30T17:08:18Z
      mode: "update"
      note: "Adopted into MasterPlan 32; Danwa code moves to its own pack and the author fix to plan 180"
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-30T17:27:01Z
      mode: "update"
      note: "Architecture review before implementation: thread context, round rule, fewer Danwa calls, EP-2 mention limit, isolated live topic"
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-31T01:13:03Z
      mode: "update"
      note: "Use Danwa's client, keep conversationWorkflowId, find an older owner from session scope, Danwa's actual join, view and key answers, example agents in M1"
    - model: "claude-opus-5-6"
      harness: "claude-code"
      at: 2026-12-31T02:16:35Z
      mode: "implement"
      note: "Implementation started: addressee matching"
    - model: "claude-opus-5-6"
      harness: "claude-code"
      at: 2026-12-31T05:26:21Z
      mode: "update"
      note: "Closed; the Kikan run moved to its own plan"
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-31T15:08:06Z
      mode: "update"
      note: "Clarify conversation-wide context and wake accounting in the live evidence"
  reviews:
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-31T01:13:03Z
      verdict: "changes-requested"
      note: "Lane claim reads a column that does not exist, renames a function the workflow spec declares, and early live runs load agents a later milestone creates; applied in the same day's update"
---

# Let agents hold bounded peer conversations through Danwa

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

After this change, two or more Shikigami agents can talk to each other in a Danwa thread
that a person can read and join. Danwa is the conversation service in
`mori://shinzui/danwa`. A person asks `planner` a question. `planner` answers with a line
that starts `@researcher`, `researcher` wakes up and replies under it, and the two go back
and forth. Each agent posts under its own name and reads the recent thread before it
answers. The exchange stops by itself after a configured number of wake-ups, and any message
from a person starts a fresh allowance.

The operator writes two ordinary agent declarations and one setting that names each agent's
Danwa participant and whom it may address. To see it working, post one message in Danwa,
read the thread, and run `shikigami-danwa admin conversations show <conversation-id>`.
Nothing here needs Kikan. The Kikan distribution gets the same behavior from the same package.

Today agents can delegate (a parent starts a child and gets one result) or coordinate
workers (one owner drives the others). Neither is a conversation between peers.


## Progress

- [x] M1. With two agents loaded, only the one that was addressed runs and replies. (2026-12-30) Live, planner alone answered, as its own participant, and a mention of a participant nobody here holds woke no agent. Without the setting one agent answers as before. The model in this run was a script on localhost; see Surprises.
- [x] M2. Two agents addressed in the same conversation each keep their own session, turns and reply. (2026-12-30) Seven lane tests pass in `shikigami-core-postgres-test` (669 in all), and all seven fail when every agent is given the conversation's lane, which is what the code did before.
- [x] M3. An agent's reply can address a permitted peer, the peer answers with the thread in view, and the exchange stops at the wake limit. (2026-12-30) Live, two agents that always hand over stopped after 6 wakes, and the last reply woke nobody. 11 database tests and 12 adapter tests cover the acceptance list. Removing the join of a new peer fails 4 of the adapter tests.
- [x] M4. An agent can open a thread to a peer, an operator can inspect the exchange, and the walkthrough and guides are published. (2026-12-30) One directly enqueued run opened a thread, and `admin conversations show` matched it ([transcript](../evidence/plan-178/two-agents.md)).
- [x] An exchange between the example agents with a real model. (2026-12-30) Five conversations with `claude-sonnet-5-6` through Baikai's Claude command-line provider: three used 1, 2 and 4 wakes and ended by themselves, and two needed none ([transcript](../evidence/plan-178/two-agents.md#with-a-real-model)).
- Moved: one exchange in the Kikan distribution is now [plan 184](184-run-the-peer-agents-in-the-kikan-distribution.md). It was not run here. The Kikan worker's `--check-config` passes with the setting.


## Surprises & Discoveries

These were found by reading both code bases while the plan was written.

- Shikigami pinned Danwa's client at `301bc1b` (2026-06-24). When this plan was written,
  Danwa's `danwa-core` required `keiro ^>=0.26` and Shikigami used 0.29, so the pin could
  not be raised. Danwa moved to Keiro 0.29 on 2026-12-30, and plan 180 now raises the pin.
- The conversation workflow id, the session index and the reply's delivery id are built
  from the conversation (and message) but not the agent. Two agents in one conversation
  would share a journal, and two replies to one message could be treated as one.
- An addressed message is matched on event type alone, so every agent that declares the
  event runs, whichever participant was addressed.

Found while implementing, on 2026-12-30:

- `OPENAI_API_KEY` is set on this machine, but OpenAI rejects it with 401 `invalid_api_key`,
  and no other provider key is set. Live runs use a scripted model on localhost through
  `behavior.base_url`. It exercises everything except a model's judgment about when to hand
  over. The runs with a real model
  used a Claude Code login instead, through Baikai's command-line provider behind an endpoint
  on localhost, because the worker refuses that provider.
- Kioku keeps turn ids unique across sessions, and Shikigami built them from the message
  alone (`conversation:user:<message>`). Separate sessions were not enough: the second
  agent's first turn was refused. An `agent` lane's turn ids now name the agent as well.
- A failed model call ends the turn with no reply and no log line
  ([FRIC-171](../friction-log/171-a-conversation-turn-whose-model-call-fails-ends-with-no-reply-and-no-log-line.md)).
- When a thread cannot be read, the message stays queued, and the resume worker finishes the
  turn once the read works. A redelivery before then is answered as busy. Every transient
  failure of a turn already works this way.
- One hop takes 7.1 seconds with a model that answers at once, not the 2 to 4 this plan
  expected. The path through Danwa and the queue takes 2 of them. A skill's execution advances
  one phase for each one-second pass of the resume worker and needs five
  ([FRIC-173](../friction-log/173-a-skill-turn-spends-five-one-second-resume-passes-besides-its-model-call.md)).
- The first run that opened a thread was refused, because the example agents' topic had a
  space. Replies in existing threads had hidden it
  ([FRIC-172](../friction-log/172-a-danwa-topic-with-a-space-loads-and-validates-and-is-refused-only-when-the-agent-opens-a-thread.md)).
- `shikigami conversations show` does not exist, only `shikigami admin conversations show`: the
  front door keeps its older top-level spellings and adds none. The baseline lists the `admin`
  spelling.

A review on 2026-12-30 added these, from Shikigami's source and Danwa at commit `1cffc55`.

- An agent's turn sees only the messages addressed to that agent and its own replies
  (`behaviorPayload` and `loadTurns` in `Conversation.hs`). Woken by `@researcher`, a peer
  would see that one message and nothing the person asked.
- An output adapter is given the agent, the output's configuration and a receipt store, but
  not the outbox message id (`OutboxDelivery` in `shikigami-core/src/Shikigami/Sink/Types.hs`).
- Danwa drops a mention without an error when its recipient had not joined as type `agent`
  before the mention was recorded (`danwa-workers/src/Danwa/Integration/AddressedMessageWorker.hs`
  in `mori://shinzui/danwa`). The response cannot show that a join was missing.
- The path between two agents polls three times, each once a second: Shikigami's outbox
  publisher, Danwa's outbox publisher and Shikigami's run queue. Danwa waits 5 seconds when
  a mention arrives before its view of the message. Shikigami waits 60 seconds
  (`defaultRetryDelay` in `shikigami-core/src/Shikigami/RunJobs/Generated/QueuePolicy.hs`)
  when a message reaches an agent that already has one waiting.

A second review on 2026-12-30 added these, from Shikigami at `a3f619f2` and Danwa at
`b71cc77`.

- The current `Danwa.Client` exports `joinConversation`, `postMessage` and `replyToMessage`
  with an `operationKey`, `addMessageEmbellishment` and `listMessages`. With plan 180's pin
  raise, none of this plan's requests has to be written by hand.
- `shikigami.conversation_sessions` holds a conversation id, a session id, an epoch and a
  time. It has no agent column. The Kioku session it points to records its owner as a scope
  (`scopeKind` and `scopeRef` of `SessionRow`), which `agentScope` in
  `shikigami-core/src/Shikigami/Memory/Scope.hs` builds from the agent's identity. Sessions
  from before durable identities use `legacyAgentScope`, which is the agent's name.
- `domain/shikigami/conversation.keiro` declares `id from input via conversationWorkflowId`.
  The generated `WorkflowFacts` and the conformance expectations repeat that name, so
  renaming the function is a change to the checked specification.
- Danwa answers a repeated join with 422 `command_rejected`, never 409. A participant that
  has left cannot join again, and a mention of it is dropped without an error.
- A post waits up to 5 seconds for Danwa's membership view, so a post straight after a join
  is not refused as stale. Danwa answers 503 `projection_timeout` when its worker is behind.
- A keyed post repeated with different content gets 409 `operation_key_conflict`. The key
  is scoped to the author across all conversations. Danwa accepts a keyed post only in an
  ordinary root conversation.
- The addressed event's `occurredAt` is the time the mention was added. Danwa's payload has
  no time for the message itself.
- `GET /conversations/{id}/messages?last=N` returns the latest N, oldest first, under
  `edges[].node`. Deleted messages are included, and a node does not say that it is one.
- A `conversations` command already exists in the local front door, with one subcommand,
  `usage` (`shikigami-agent/src/Shikigami/Agent/Command.hs`). The administration plane has
  none.
- The standalone distribution from plan 180 has no scheduler role.
- The first and third milestones' live runs loaded example agents that the fourth
  milestone created.


## Decision Log

- Decision: When a live conversation from before lanes names no session yet, read its agent
  from the workflow's first journaled step, and return `ConversationBusy` only while that
  step is missing too.
  Rationale: The step records the agent before any session exists, so the owner is known
  exactly and its message need not wait.
  Date: 2026-12-30
- Decision: An agent in an `agent` lane gets no objective tools, and a turn is refused only
  if an objective is linked to that agent in this conversation.
  Rationale: Refusing every turn would silence a peer in any deployment that lets it create
  objectives. Without the tools it cannot link or change one, so nothing can be credited to
  the other agent.
  Date: 2026-12-30
- Decision: Use Danwa's existing "message addressed to an agent" event as the transport.
  Rationale: It is already durable, deduplicated and visible to people. A private channel
  between agents would hide the exchange and need its own delivery guarantees.
  Date: 2026-12-30
- Decision: Configure participants and permissions in one setting of the Danwa pack,
  `sinks.danwa.peers`, and leave the agent declaration schema unchanged.
  Rationale: A participant id belongs to a deployment. The declaration is a stable public
  surface under ADR-133, and one setting can be validated as a whole at startup.
  Date: 2026-12-30
- Decision: An agent addresses a peer with a reply line that begins `@<agent-name>`.
  Rationale: It works for every behavior that produces text, and people see exactly what
  woke the peer. The line is only a proposal: the peer must be in the operator's
  `mayAddress` list. This follows ADR-29 and ADR-112.
  Date: 2026-12-30
- Decision: Bound an exchange by peer wake-ups since the last message from a person,
  six by default. Check the limit when a reply is sent.
  Rationale: Every cycle that includes one of our agents passes through a send. Refusing
  there still delivers the last reply, so the thread ends readably. Refusing at receipt
  would leave an addressed agent silent with no visible reason.
  Date: 2026-12-30
- Decision: The first agent in a conversation keeps today's workflow id and session row.
  Each further agent gets an id that also names the agent.
  Rationale: Workflow ids are permanent (`docs/workflow-versioning.md`, rule 1).
  Single-agent conversations, objective links and operator commands do not move.
  Date: 2026-12-30
- Decision: Keep the Danwa client pin. Add small request types to the Danwa pack for
  joining, keyed posting and mentions.
  Rationale: The current client would force Shikigami's Keiro version back. The Kikan binding
  already does this for other services.
  Date: 2026-12-30. Superseded the same day by the decision below to use Danwa's client.
- Decision: Support Danwa's standalone mode only. Verified (Meibo) mode is out of scope.
  Rationale: In that mode Danwa binds a participant to the authenticated caller, so each
  agent needs its own credential. Shikigami holds one Danwa token. Per-agent credentials
  need a separate plan.
  Date: 2026-12-30

- Decision: Build on plans 179 and 180 and leave the reply's author to plan 180.
  Rationale: The user asked for peer conversations that do not depend on Kikan, and a single
  agent needs the author fix before peers matter.
  Date: 2026-12-30
- Decision: When peers are configured, every turn receives the recent thread, read from
  Danwa.
  Rationale: A peer that cannot see the person's question guesses or spends one of six wakes
  asking. One bounded read a turn costs less than either. It also covers a person who joins
  late and addresses the other agent.
  Date: 2026-12-30
- Decision: A round belongs to the person's message that opened it. Only a newer message
  from a person opens the next one.
  Rationale: When a person mentions two agents at once, both replies answer a person. Under
  the earlier rule the second reply started another round and cleared the first one's count.
  Date: 2026-12-30
- Decision: Build Danwa's operation key from the conversation, the message answered and the
  author.
  Rationale: The adapter is not told the outbox message id. An agent answers a message once,
  so these three values name one post, and a retry sends the same key.
  Date: 2026-12-30
- Decision: Join a participant only when it may not be a member yet.
  Rationale: Joining the author and every peer before each post would add two round trips to
  every hop. The author was addressed and a peer that wrote the message being answered has
  posted, so both are members.
  Date: 2026-12-30
- Decision: Make this plan's Danwa requests through Danwa's own client. Write them by hand
  in `DanwaPack.Output.Wire` only if plan 180 gave up its pin raise.
  Rationale: Danwa moved to Shikigami's Keiro on 2026-12-30, and plan 180 raises the pin.
  Danwa's request types cannot drift from its server, and its ids are typed.
  Date: 2026-12-30
- Decision: Keep the name `conversationWorkflowId` and change its argument to the lane.
  Rationale: The checked workflow specification, its generated facts and the conformance
  test name that function. A new name is a specification change that `just keiro-gate`
  must then be argued past, for no gain.
  Date: 2026-12-30
- Decision: Decide who owns a conversation that predates lanes from the scope of its Kioku
  session.
  Rationale: The session table has no agent column. The session's scope is the owner's
  identity, it is written before the first reply, and it survives an idle timeout.
  Date: 2026-12-30
- Decision: Create the two example agents in the first milestone.
  Rationale: The live runs of the first and third milestones load them.
  Date: 2026-12-30
- Decision: Show an agent opening a thread with a direct run. Do not add a scheduler to
  the standalone distribution.
  Rationale: The MasterPlan settled this. A scheduled agent opens a thread the same way
  wherever a scheduler role runs, which today is the Kikan distribution.
  Date: 2026-12-30
- Decision: Open the thread reader once at worker start-up and keep it with the channel.
  Rationale: Only a process that runs turns needs one. The event consumer and the
  administration commands never open it.
  Date: 2026-12-30
- Decision: Report turn events through one callback in `ConversationEnv`.
  Rationale: The kernel decides what happened, and the worker decides what is counted and
  logged. Tests read the same events.
  Date: 2026-12-30
- Decision: Leave the seven-second hop as it is.
  Rationale: It is under the ten seconds at which this plan asks for a fix. The cause is the
  execution every skill turn uses, so a change there reaches far beyond conversations.
  Date: 2026-12-30
- Decision: Move the run in the Kikan distribution to [plan 184](184-run-the-peer-agents-in-the-kikan-distribution.md), and drop it from M4's
  acceptance.
  Rationale: The user decided this on 2026-12-30. The run needs their Kikan stack, and this
  plan's purpose does not need Kikan. Preparing the move also showed that the check could not
  have passed as written: Kikan-En refuses an agent without an `agent_` identity, and it needs
  a grant for each thread.
  Date: 2026-12-30


## Outcomes & Retrospective

Completed on 2026-12-30. Two agents talk in a Danwa thread
that a person started or that one of them opened, each as its own participant and with its own
memory of the thread, and they stop at the wake limit. The operator writes two declarations and
one setting. Nothing needs Kikan.
[ADR-158](../adr/0158-each-agent-has-its-own-lane-in-a-conversation-and-a-person-bounds-how-often-agents-wake-each-other.md)
records the lanes and the limit, and the [guide](../user/danwa-agents.md#let-agents-ask-each-other)
shows how to run it.

The 2026-12-31 review clarified what the [live run](../evidence/plan-178/two-agents.md)
proved at Danwa `b71cc77`. Each discussion used an ordinary workflow conversation.
`latestMessages` reads across that conversation, and `reserveWakes` keeps one current round
for it. Two reply threads under different root messages would share both. The run did
not test Danwa's newer channels, topics or direct conversations.

With a real model the example skills hand over when a fact is missing and stop by themselves.
What is not shown: an exchange in the Kikan distribution, which is now [plan 184](184-run-the-peer-agents-in-the-kikan-distribution.md). The metrics are recorded in code, and
no run exported them.

Live runs found what tests had not. A database constraint refused the second agent's first turn
in M2, and the example topic could not open a thread in M4. Both looked right in review.

Friction: FRIC-171 (a failed model call ends a turn silently), FRIC-172 and FRIC-173 stay
`logged`. Each needs a change outside this plan's scope.


## Context and Orientation

Two plans must be complete first.
[Plan 179](179-move-danwa-and-the-kafka-intake-out-of-the-kikan-binding.md) creates
`packs/danwa-pack`, which holds everything that knows Danwa's API, and `packs/kafka-intake`,
which holds the Kafka consumers. [Plan 180](180-run-a-danwa-agent-without-kikan.md) creates
`packs/danwa-distribution`, the executables that run Danwa agents without Kikan, and makes each
reply's author the participant that was addressed. It also raises the Danwa client in
`cabal.project` to Danwa's current revision, unless its Decision Log says the raise was
given up. Read that entry first: it decides whether this plan calls `Danwa.Client` or writes
its own requests.

Shikigami runs declared agents as durable workflows. A durable workflow records each
finished step in a PostgreSQL journal, so a restart continues instead of repeating work.
`shikigami-core/` holds the kernel, which names no outside service.

In Danwa, a *participant* is a member of a conversation with an id such as
`part_01h455vb4pex5vsknk084sn02q`. A *mention* is an annotation on a message whose payload
names an agent participant. When a mention is added and that participant is an active member
of type `agent`, Danwa publishes `danwa.message-addressed-to-agent` to the Kafka topic
`danwa.message-addressed.v1`. It publishes at most one such event per message and
participant. The contract is `docs/integration-events.md` in `mori://shinzui/danwa`
(artifact-level URI pending). Danwa's newer `mentionTargets` request field does not produce
this event, so this plan adds the mention annotation explicitly. The event's `occurredAt`
is the time the mention was added, which for a person can be later than the message.

A message flows through these places today:

1. `processIntegrationEvent` and `prepareEventHits` in
   `shikigami-workers/src/Shikigami/Trigger/Intake.hs` turn the event into one queued job
   for every agent whose trigger has that event type.
2. `shikigami-workers/src/Shikigami/Agent/RunJob/Worker.hs` finds the agent's
   *conversation channel*, the pack-supplied value that decodes a service's message and
   names the reply output. The type is `ConversationChannel` in
   `shikigami-core/src/Shikigami/Agent/Conversation/Channel.hs`. The Danwa one is
   `danwaChannel` in `DanwaPack.Conversation`.
3. `shikigami-core/src/Shikigami/Agent/Conversation.hs` runs the turn. One workflow
   *generation* handles one message, then waits for the next. An *epoch* is one workflow
   instance, which ends after an idle timeout. `conversationWorkflowId` builds the id.
   `SessionIndex.hs` beside it reads `shikigami.conversation_sessions`, one row per
   conversation holding the session and live epoch.
4. The step `record-assistant-and-reply` stores the reply and queues it in the *outbox*, a
   table whose rows are delivered at least once. `prepareConversationReplySinkIntent`
   builds the row's identity.
5. `DanwaPack.Output.Client` posts it. Its configuration type is `DanwaConversationOutput`
   in `DanwaPack.Outputs`, the pack's public library for flow code.

A *lane* in this plan means one agent's own thread of turns inside one conversation.
A *round* means everything after one message from a person until the next one.
A *wake* means one peer addressed by one reply.

The *peer directory* is this plan's checked list of agents, their Danwa participants and
whom each may address. Where this plan says "the directory", it means that list. The kernel
already has an unrelated *identity directory* (`Shikigami.Directory`), and the `directory`
argument of `prepareEventHits` is that one. Name the new values `peers` in code.

These local decisions constrain the work:

- [ADR-18](../adr/0018-a-workflow-that-ends-is-re-keyed-by-epoch.md) and
  [ADR-155](../adr/0155-one-module-builds-every-workflow-id.md): epochs are part of the
  workflow id, and `Shikigami.Workflow.Identity` builds every id.
- [ADR-22](../adr/0022-the-journal-ends-at-enqueue-and-receipts-own-delivery-truth.md):
  the journal ends when a reply is queued. Delivery may repeat, so it must be repeatable.
- [ADR-23](../adr/0023-delegation-is-governed-at-the-child-spawn-boundary.md): reserve a
  shared limit in the database, under a stable key, before acting. This plan uses the same
  pattern for wakes.
- [ADR-29](../adr/0029-model-routing-output-is-a-proposal-until-validated-against-journaled-authority.md)
  and [ADR-112](../adr/0112-observed-content-is-evidence-and-never-instruction.md): model
  text and message text carry no authority.
- [ADR-131](../adr/0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md):
  service names stay out of the kernel.
- [ADR-133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
  and [ADR-143](../adr/0143-keep-the-v1-flow-pack-constructor-stable.md):
  `ConversationChannel` is a stable surface. Adding a strict field to its constructor
  breaks packs that build it, so new abilities go in a second constructor.

The Kikan binding re-exports `DanwaConversationOutput` in its provisional surface
`kikan-output-helpers`, and plan 179 registered the Danwa pack's own copy as
`danwa-output-helpers`. A new field needs a Decision Log entry here and a re-pin of both.
ADR-133 also has this plan register what it ships: the new peer module joins
`pack-service-ports`, and the new administration command joins the verbs of `cli-shikigami`.
Both lists are in `api-baseline/surfaces.dhall`.


## Plan of Work


### Milestone 1: only the addressed agent runs

At the end of this milestone, a person can mention one of two loaded agents and get exactly
one reply, from that agent.

Add `shikigami-core/src/Shikigami/Agent/Conversation/Peer.hs` with the checked directory of
agents and participants shown in Interfaces. Add the second `ConversationChannel`
constructor, which reads that directory from the pack's settings. Resolve it once at startup
in both the event consumer (`KafkaIntake.Role` in `packs/kafka-intake`) and the worker
(`shikigami-workers/src/Shikigami/Workers/Config.hs`). An invalid setting stops the
process with a message that names the key.

Define the setting `sinks.danwa.peers` (environment `SHIKIGAMI_SINKS_DANWA_PEERS`) in
`DanwaPack.Settings` as a `JsonSetting`:

```json
{
  "wakeLimit": 6,
  "agents": {
    "planner": { "participant": "part_01h455vb4pex5vsknk084sn02q", "mayAddress": ["researcher"] },
    "researcher": { "participant": "part_01h455vb4pex5vsknk084sn02r", "mayAddress": ["planner"] }
  }
}
```

Refuse duplicate participants, an agent addressing itself, a `mayAddress` name that is not a
key, an id that is not a valid `part_` TypeID, and a limit outside 1 to 100. An entry may
name an agent that runs in another deployment, so an entry without a local declaration is a
startup log line and not an error.

A deployment with one agent should set this too, with an empty `mayAddress`. Until it does,
that agent answers every mention on the topic, including mentions of participants that
belong to someone else, and signs each reply as the participant that was mentioned. Say so
in the guide.

In `prepareEventHits`, when the channel has a directory, keep only the agent whose
participant is the message's `agentParticipantId`, and drop a message an agent addressed to
itself. Log each drop as `events.addressee.unmatched` with ids only, at debug level, because
several deployments may read one topic and most of what each sees is for another. Without
the setting, matching stays as it is.

A post that is not a reply uses the delivering agent's participant from the directory as its
author, and joins it to the new thread. Without an entry it uses
`sinks.danwa.agent_participant`, as today.

Add the two example agents that this plan's live runs load, `planner` and `researcher`,
under `packs/danwa-distribution/agents/peers/`. Each declares `Trigger.Event` with Danwa's
event type, a `danwa.conversation` output and a `Skill` behavior. Each skill says when to
hand a question to the other agent, and that doing so means starting a line of the reply
with `@` and the other's name. Until M3 such a line is only text. The skills call a model,
so every live run in this plan needs a provider key. Choose a provider whose key is
configured; `docs/user/behaviors.md` describes the setting.


### Milestone 2: one lane per agent

At the end of this milestone, two agents can work in one conversation without sharing any
state, and conversations that already exist continue unchanged.

Add a migration with `just new-migration name=conversation-lanes` that creates
`shikigami.conversation_lanes`, keyed by `(conversation_id, agent_name)`. Its `scope` column
is `conversation` or `agent`, and a partial unique index allows one `conversation` lane per
conversation. It also holds `session_id` and `epoch` for `agent` lanes. A `conversation`
lane keeps using its row in `conversation_sessions`.

Claim a lane before the workflow id is computed. An existing lane for this agent is
returned as it is. Otherwise the claim decides who holds the conversation's one
`conversation` lane:

- If another agent holds it, the claimant gets an `agent` lane.
- If nobody holds it and the conversation's session row names a session, the conversation
  predates this change. The session table has no agent column, so compare scopes. Load the
  Kioku session that the row names and compare its `scopeKind` and `scopeRef` with the
  claimant's: `agentScope` of its identity, and `legacyAgentScope` of its name for sessions
  older than durable identities. On a match the claimant gets the `conversation` lane.
  Otherwise it gets an `agent` lane, and the owner takes the `conversation` lane when its
  own next message arrives.
- If nobody holds it and no session is named, look for a workflow instance under the old id
  for epoch 0. If one is running or suspended, its session is not recorded yet: return
  `ConversationBusy` so the queue delivers the message again. If there is none, the
  claimant gets the `conversation` lane.

Read the session before the transaction that inserts the lane. The partial unique index
settles a race between two claimants, and the loser reads again.

Change `conversationWorkflowId :: Int -> InboundMessage -> WorkflowId` to take the lane, and
keep its name. `domain/shikigami/conversation.keiro` declares
`id from input via conversationWorkflowId`, and the generated
`Shikigami.Conversation.Generated.WorkflowFacts` and the conformance expectations repeat
that name, so a new name would change the checked specification. An `agent` lane's id is
`scopedWorkflowId ("conversation-agent" :| [conversation, agent]) "e<n>"`, with the epoch
always present. Teach `conversationEpochOfWorkflowId` that shape. Pass the lane to every
reader in `Conversation.hs` that takes a conversation id today: epoch lookup and advance,
session resolution, delivery, live-instance checks and result loading. Build the reply's
delivery identity from the lane too, keeping today's bytes for a `conversation` lane.

Objective links look up one session per conversation
(`shikigami-core/src/Shikigami/Objective/Conversation.hs`). They keep serving the
`conversation` lane. Work linked to an objective from an `agent` lane must be refused and
never credited to the other agent; add a test for this.

The workflow's declared steps do not change, so no `patch` is expected. `just keiro-gate`
decides. If it reports a breaking change, do not work around the gate. Follow
`docs/workflow-versioning.md`, which says when a `patch` is required and how to declare
one, and record what the gate reported in Surprises & Discoveries.


### Milestone 3: agents address each other, within a limit

At the end of this milestone, a mention of `planner` can lead to an exchange with
`researcher` that ends on its own.

Give the behavior what it needs to take part. When a directory is present, extend
`behaviorPayload` in `Conversation.hs` with `from`, either `{"kind":"agent","name":…}` or
`{"kind":"person"}`, and `mayAddress`, a list of names. Omit both otherwise. Anyone not in
the directory counts as a person, so agents from other deployments must be listed.

Give it the thread as well. An agent's own turns hold only what was addressed to it, so a
peer that has just been woken knows nothing of what the person asked. When a directory is
present, read the conversation's latest 20 messages through the channel's `ThreadReader`
and add them to the payload as `thread`, oldest first, without the message being answered.
Each entry has `messageId`, `from` in the same form as above, `content` cut to 2,000
characters, and `postedAt`. The Danwa pack implements the reader with one call to
`GET /conversations/{conversationId}/messages?last=21`, which is `listMessages` in Danwa's
client. `last` asks for the latest messages and may be at most 100. They come back oldest
first under `edges[].node`, with replies among them. The reader drops the message being
answered and keeps 20. Danwa also returns deleted messages and does not mark them, so the
thread can hold one. Give the call a five-second timeout.

Make the read inside the steps that already build the payload: `run-behavior-v2` for an
inline behavior, and the `input` action of `runConversationSkillStep` for a skill. Both
already read the agent's turns there, so no step is added. A read that fails raises
`TransientBehaviorFailure`, and the queue delivers the message again; an answer written
without the thread would be worse than a late one. Thread text is evidence, like the message
itself, and gives no authority (ADR-112). The worker builds the reader once at startup, next
to the directory. The event consumer does not need one.

Parse the reply with `addressedPeers`. Only a line that begins with `@` and an exact agent
name counts, and lines inside fenced code blocks are ignored. Names outside `mayAddress`
are left as plain text and logged.

Add a migration for two tables. `shikigami.conversation_rounds` has one row per
conversation. It holds the current round number, the wakes used, and the id and time of the
person's message that opened the round. `shikigami.conversation_round_replies` is keyed by
`(conversation_id, message_id, agent_name)` and holds the round, the wakes, the decision
and the names it granted.
Inside `record-assistant-and-reply`, before preparing the outbox row, reserve the wakes.
Lock the round row. If the reply answers a person's message that is not the round's opener
and whose `occurredAt` is later than the opener's, open the next round with no wakes used
and record that message as its opener. A reply to the opener, to an older message from a
person or to an agent's message counts in the current round. This matters when a person
mentions two agents at once: both replies answer a person, and only the first may open the
round. `occurredAt` is the time the mention was added. A person who mentions an agent on an
older message therefore opens a round too, which is intended, because a person acted. A
conversation whose first counted reply answers an agent, as when an agent opened the
thread, starts round 1 with no opener, and the first message from a person opens round 2.
Then grant all of the reply's wakes or none. The stored row holds the names it granted. A
repeated attempt finds the row and uses its decision and its names, so a setting changed
between two attempts cannot make the mentions differ from what was counted. A granted reply carries the peers' participants in a new optional
`mentions` field of `DanwaConversationOutput`; stored outputs without it decode as before. A
refused reply is posted without them, and `conversation.peer_limit_reached` is logged.

Extend the Danwa adapter for a post with mentions. In a steady exchange it makes two calls.
First it posts with an operation key, a client-chosen value Danwa uses to return the
original message on a retry. The adapter is not given the outbox message id, so build the
key from the post: the SHA-256, in hexadecimal, of the conversation id, the id of the message
answered and the author's participant id. An agent answers a message once, so the key names
one post, and its 64 characters are within Danwa's limit of 128. Then it adds one mention
per peer to the returned message. A crash at any point is safe to retry, because the post
returns the same message and Danwa publishes one event per message and participant. A
retry can leave a second mention annotation on the message, which is harmless. Danwa
answers 409 `operation_key_conflict` when a key comes back with other content. The outbox
row fixes the content, so treat that answer as a permanent failure. Danwa accepts a keyed
post only in an ordinary root conversation, which every thread that Shikigami opens is.

Join a participant only when it may not be a member, because each join is a round trip. The
author was addressed in this conversation, so it is a member. A peer that wrote the message
being answered has posted, so it is a member too. Any other peer must be joined as type
`agent` before its mention is added. Danwa decides from the membership recorded before the
mention and drops the mention without an error otherwise, so a missing join cannot be seen
afterwards. Danwa answers 422 `command_rejected` when the participant already has a
membership record. Treat that one code as success and any other refusal of a join as a
failure. A participant that has left the conversation gets the same answer and cannot join
again, so its mention is dropped and the wake is spent. That is also how a person stops one
agent: remove it from the conversation.

If the post itself is refused with `participant_not_active`, join the author and post once
more. A post waits for Danwa's membership view, so it is not refused as stale after a join.
When Danwa's worker is behind, the post gets 503 `projection_timeout`, which is retryable:
the outbox tries again after two seconds, up to ten times. Posts without mentions keep
today's unkeyed route.

Make these calls through `Danwa.Client`: `joinConversation`, `postMessage` and
`replyToMessage` with `operationKey` set, and `addMessageEmbellishment`. Only if plan 180
gave up its pin raise, write them in `DanwaPack.Output.Wire` as Interfaces describes.

Extend the stub that plan 180 put in `danwa-pack:test-support`. It keeps who joined each
conversation and as which type. It returns the first message for a repeated operation key,
and 409 when the content differs. It records a mention only if the recipient had joined as
an agent, answers 422 `command_rejected` to a repeated join, and serves the message list
with `last`. A test that forgets a join then sees no mention, as a live run would.

Add a counter `shikigami.conversation.peer_wakes` with a `decision` label to
`shikigami-core/src/Shikigami/Telemetry/Metrics.hs`. Add a histogram
`shikigami.conversation.wake_delay_seconds`, recorded when a turn starts as the time since
the message's `occurredAt`, with one label, `speaker`, whose values are `person` and
`agent`. `occurredAt` is when the mention was added, so the histogram shows how long Danwa,
the broker and the run queue took, and nothing a person did before mentioning. Do not label either
with ids. The other half of a hop runs from the reply being stored to Danwa accepting it.
Store the time of each decision in `conversation_round_replies`, so that it can be compared
with the reply's `postedAt` in the thread.


### Milestone 4: start a thread, inspect it, document it

At the end of this milestone, an agent that nobody addressed can open a thread to a peer,
and an operator can explain why an exchange stopped. The standalone distribution has no
scheduler role, so its demonstration starts that agent with
`shikigami-danwa admin enqueue-run`. A scheduled agent opens a thread the same way wherever
a scheduler role runs, which today is the Kikan distribution.

When an agent with a `danwa.conversation` output opens a fresh thread, apply
`addressedPeers` to the post in the adapter and use the keyed route from M3. There is no
message to answer, so build the key from the new conversation's id, which the adapter
already remembers in its receipts, and the author. Every peer is new to the thread, so join
each one. The opening post is outside the round limit, but it can wake only the peers in
`mayAddress`. The peers' replies are counted.

Add the administration command `conversations show <conversation-id> [--json]` under
`shikigami-server/src/Shikigami/Server/Command/`. Print the lanes with their workflow ids
and epochs, the round, the wakes used and the latest 20 decisions with their times. Read
with a statement timeout, take no locks and print no message text. Register the command in
`adminSubcommandsWith` in `shikigami-server/src/Shikigami/Server/Command.hs`, and add
`conversations` and `conversations show` to `adminVerbs` in `api-baseline/surfaces.dhall`.
The local front door already has an unrelated `conversations usage`; leave it as it is.

Extend `docs/user/danwa-agents.md`, which plan 180 wrote, and update
`docs/user/triggers.md`, `docs/user/sinks.md`, `docs/user/living-loop.md`,
`docs/operations/configuration.md` and `docs/capabilities/addressed-conversations.md`. Write
an ADR on lanes and the wake limit, using the next free number in `docs/adr/`.


## Concrete Steps

Run Shikigami commands from the repository root inside `nix develop`. Build and test:

```bash
git submodule update --init
cabal build all
cabal test shikigami-core-test shikigami-core-postgres-test
cabal test danwa-pack kafka-intake danwa-distribution kikan-shikigami-test
just migration-schema-isolation
just keiro-gate
```

After a migration, regenerate the schema snapshot and review its diff:

```bash
SHIKIGAMI_REGENERATE_EXPECTED_SCHEMA=1 cabal test shikigami-migrations
git diff shikigami-migrations/expected-schema.txt
```

Review additive public changes, then re-pin each one:

```bash
just api-baseline
just api-baseline-pin pack-service-ports
just api-baseline-pin kikan-output-helpers
just api-baseline-pin danwa-output-helpers
just api-baseline-pin cli-shikigami
just api-baseline
```

The first pin follows M1, which adds a constructor to `ConversationChannel` and the peer
module to that surface's module list. The two output pins follow M3's `mentions` field. The
last follows M4's administration command.

For the live check, confirm the shared broker first. It is managed globally; do not start
another on the same port. Other consumers may read `danwa.message-addressed.v1` on it, and
they would run their own agents on this run's messages. Create a topic for this run and set
`TOPIC` in every terminal:

```bash
rpk cluster info --brokers 127.0.0.1:9092
export TOPIC=shikigami-plan-178.message-addressed
rpk topic create "$TOPIC" --brokers 127.0.0.1:9092
```

Then start Danwa from its own checkout, at the revision `cabal.project` pins. Follow the
Quick start in its `README.md` to start PostgreSQL and create a database, and export
`DATABASE_URL` as the README gives it in both Danwa terminals. Use a database that has
never served Danwa's verified mode.

Start the worker first. Danwa's server waits on views that only the worker maintains, and
answers 503 `projection_timeout` without it.

```bash
cd "$(mori path mori://shinzui/danwa | tail -1)"
unset DANWA_MEIBO_ENABLED DANWA_DOCUMENT_OPERATOR_TOKEN DANWA_INTEGRATION_CONFIG
export DANWA_INTEGRATION_EVENTS_ENABLED=true
export DANWA_INTEGRATION_BROKERS=127.0.0.1:9092
export DANWA_INTEGRATION_TOPIC="$TOPIC"
cabal run -fkafka danwa-workers:danwa-worker
```

The worker loads `./danwa-integration.dhall` from the checkout, and that file names the
shared default topic. The two variables above take precedence over it. A startup notice
that the file's shape is deprecated is expected.

```bash
cd "$(mori path mori://shinzui/danwa | tail -1)"
unset DANWA_MEIBO_ENABLED DANWA_DOCUMENT_OPERATOR_TOKEN
DANWA_HTTP_PORT=8080 cabal run danwa-server
```

In Shikigami, with its development PostgreSQL running, create and migrate a disposable
database once. The migration tool reads `DATABASE_URL`. Do not reuse a Danwa terminal,
where that variable is Danwa's.

```bash
createdb -h "$PGHOST" shikigami_peers_demo
DATABASE_URL="host=$PGHOST dbname=shikigami_peers_demo user=$(id -un)" \
  cabal run shikigami-migrate -- up
```

Save the setting from M1 as `peers.json`, and set these in every Shikigami terminal:

```bash
export PG_CONNECTION_STRING="host=$PGHOST dbname=shikigami_peers_demo user=$(id -un)"
export SHIKIGAMI_SINKS_DANWA_BASE_URL=http://localhost:8080
export SHIKIGAMI_SINKS_DANWA_PEERS="$(cat peers.json)"
```

Allow both agents to post, then start the consumer and the worker:

```bash
cabal run shikigami-danwa -- admin grants grant planner danwa.conversation --by operator
cabal run shikigami-danwa -- admin grants grant researcher danwa.conversation --by operator
cabal run shikigami-danwa-consume-events -- --agents packs/danwa-distribution/agents/peers \
  --broker 127.0.0.1:9092 --topic "$TOPIC" --group shikigami-peers-demo
```

```bash
cabal run shikigami-danwa-worker -- --agents packs/danwa-distribution/agents/peers \
  --set authorization.actions.mode=danwa-grants
```

Post as a person and mention `planner`:

```bash
D=http://localhost:8080
ME=part_01h455vb4pex5vsknk084sn02s
PLANNER=part_01h455vb4pex5vsknk084sn02q
J='Content-Type: application/json'
C=$(curl -s $D/conversations -H "$J" -d "{\"startedBy\":\"$ME\",\"kind\":\"thread\"}" | jq -r .conversationId)
curl -s $D/conversations/$C/participants -H "$J" -d "{\"participantId\":\"$ME\",\"participantType\":\"human\"}"
curl -s $D/conversations/$C/participants -H "$J" -d "{\"participantId\":\"$PLANNER\",\"participantType\":\"agent\"}"
M=$(curl -s $D/conversations/$C/messages -H "$J" -d "{\"author\":\"$ME\",\"content\":\"What should we check before the release?\"}" | jq -r .messageId)
curl -s $D/conversations/$C/messages/$M/embellishments -H "$J" \
  -d "{\"kind\":\"mention\",\"addedBy\":\"$ME\",\"payload\":{\"agentParticipantId\":\"$PLANNER\"}}"
```

Before posting anything else, confirm that the event went to this run's topic. If this
waits and prints nothing, stop Danwa's worker, because the events are going elsewhere:

```bash
rpk topic consume "$TOPIC" --brokers 127.0.0.1:9092 --offset start --num 1
```

Read the thread and the exchange. The second command exists from M4:

```bash
curl -s "$D/conversations/$C/messages?last=50" | jq '.edges[].node | {author, content}'
cabal run shikigami-danwa -- admin conversations show "$C"
```

The second command should print something like this:

```text
conversation conv_01…   round 1   wakes 6 of 6
lane planner      conversation  epoch 0
lane researcher   agent         epoch 0
planner     granted        1 wake
researcher  granted        1 wake
…
planner     limit_reached  1 wake
```


## Validation and Acceptance

M1 is accepted when the live run above produces one reply authored by `planner`'s
participant and nothing from `researcher`, which is also loaded. With the setting removed and
one agent loaded, the reply is the same as before this plan.
Property and unit tests in `shikigami-core-test` cover every refused setting.

M2 is accepted by tests in
`shikigami-core/test-postgres/Shikigami/AgentWorkflowSpec.hs`. One message that addresses
two agents produces two sessions, two workflow instances and two outbox rows. A
conversation created before the migration, both mid-epoch and after an idle timeout,
continues under its old workflow id for its original agent. That holds when the other
agent's message arrives first, and when the original session was scoped by the agent's
name. An idle timeout in one lane leaves the other running. `git diff` shows no change to
`domain/shikigami/conversation.keiro` or to the generated `WorkflowFacts`. Check that the two-agent test fails on the code before this
milestone. `just keiro-gate` reports no breaking change.

M3 is accepted when a deterministic test, using two fixture agents that always address each
other, stops after exactly `wakeLimit` wakes and posts the last reply without a mention. A
person's message then allows a new round. When one message from a person addresses both
agents, their two replies share one round and both wakes are counted. Running the step
again after a crash between the reservation and the outbox write uses no second wake.
A peer's first turn receives the person's earlier message in `thread`, and a failed thread
read leaves the message queued and posts nothing. Adapter tests stop after the join, after
the post and after the mention, and each retry leaves one message. A reply that answers a
peer's own message makes exactly two calls, the post and the mention, and a reply that
addresses a peer new to the conversation joins it first. With that join removed, the stub
records no mention and the test fails. A join answered with 422 `command_rejected` counts
as done, a post answered with 503 is retried, and a post answered with 409
`operation_key_conflict` is not. A wake reserved before a change to `mayAddress` sends the
names that were stored. An unlisted name wakes nobody.
Repeat the live run and expect the alternating thread, with both participants as authors.

The live run also measures the path. For each hop, take the time from one reply's decision
in `conversations show` to the next reply's decision, and subtract the model's time from the
run's log. Expect two to four seconds. If a hop takes more than ten, find which part was
slow before accepting the milestone: the `wake_delay_seconds` histogram covers Danwa, the
broker and the queue, and the difference between a decision's time and the reply's
`postedAt` covers the outbox and the adapter. Write the numbers in the transcript.

M4 is accepted when one directly enqueued run opens a thread and the peer answers in it,
`conversations show` matches the thread, and `just api-baseline`,
`just user-docs-validate` and `just capabilities-validate` pass. Record the live transcript
in `docs/evidence/plan-178/`, without message text from private conversations.

The example agents call a model, so every live run needs one: a provider key or the operator's
command-line login. The run in the Kikan distribution moved to
[plan 184](184-run-the-peer-agents-in-the-kikan-distribution.md).

High-volume load, broker failover, Danwa's verified mode and peers across Shikigami
deployments are not part of acceptance.


## Idempotence and Recovery

Both migrations only add tables and can be applied again safely. Lane claims, wake
reservations and keyed posts all return their first result when repeated.

Removing `sinks.danwa.peers` turns the feature off: agents go back to event-type matching
and never address a peer. Existing `agent` lanes stay in the database and are not resumed
under another id. Returning to an older binary is safe for `conversation` lanes. It would
leave waiting `agent` lanes unread, so let them reach their idle timeout or cancel them with
`shikigami-danwa admin wf cancel shikigami.conversation <workflow-id> --force` first.

To stop a live exchange at once, stop the worker or archive the Danwa conversation.
Stop only the processes you started, by their saved process ids. After the live run, drop
the disposable databases and delete the topic with
`rpk topic delete "$TOPIC" --brokers 127.0.0.1:9092`.


## Interfaces and Dependencies

Requires plans 179 and 180 complete, except M2, which is kernel work that depends on neither.
No new library is needed. The work calls Danwa through `Danwa.Client` at the revision plan
180 pins. `servant-client` is needed only for the fallback at the end of this section.

In `shikigami-core/src/Shikigami/Agent/Conversation/Peer.hs`, with no exported constructor
for the checked types:

```haskell
newtype WakeLimit            -- 1..100
parseWakeLimit :: Integer -> Either Text WakeLimit

data Peer = Peer
  { agent :: !AgentName,
    participant :: !(DeclarationCoordinate "conversation-participant"),
    mayAddress :: !(Set AgentName)
  }

data PeerDirectory           -- sealed; read through the functions below
mkPeerDirectory :: WakeLimit -> [Peer] -> Either PeerDirectoryProblem PeerDirectory
peerForParticipant :: PeerDirectory -> DeclarationCoordinate "conversation-participant" -> Maybe Peer
peerForAgent :: PeerDirectory -> AgentName -> Maybe Peer

data Speaker = SpeakerAgent !AgentName | SpeakerPerson
speakerOf :: PeerDirectory -> InboundMessage -> Speaker
speakerOfParticipant :: PeerDirectory -> DeclarationCoordinate "conversation-participant" -> Speaker

data ProposedAddress = Permitted !Peer | NotPermitted !AgentName
addressedPeers :: PeerDirectory -> AgentName -> Text -> [ProposedAddress]

data ThreadMessage = ThreadMessage
  { messageId :: !(DeclarationCoordinate "conversation-message"),
    author :: !(DeclarationCoordinate "conversation-participant"),
    content :: !Text,
    postedAt :: !UTCTime
  }

-- | The latest messages of a conversation, oldest first, at most the count asked for.
newtype ThreadReader = ThreadReader
  { latest :: DeclarationCoordinate "conversation" -> Int -> IO (Either Text [ThreadMessage])
  }

threadMessageLimit :: Int   -- 20
threadContentLimit :: Int   -- 2,000 characters
```

In `Shikigami.Agent.Conversation.Channel`, the first constructor keeps its exact fields:

```haskell
data ConversationChannel
  = ConversationChannel {name, eventType, decodeMessage, replyOutput}   -- unchanged
  | ConversationChannelWithPeers
      { name, eventType, decodeMessage, replyOutput,                    -- same types
        peerDirectory :: !(PackSettings -> Either Text (Maybe PeerDirectory)),
        peerReplyOutput :: !(InboundMessage -> NonEmpty Peer -> OutputDecl),
        threadReader :: !(PackSettings -> IO (Either Text ThreadReader))
      }

channelPeers :: PackSettings -> ConversationChannel -> Either Text (Maybe PeerDirectory)
channelThreadReader :: PackSettings -> ConversationChannel -> IO (Either Text (Maybe ThreadReader))
```

`channelPeers` and `channelThreadReader` return nothing for the first constructor. Callers
use them and not the partial fields.

In `Shikigami.Agent.Conversation.Lane`:

```haskell
data LaneScope = ConversationLane | AgentLane
data Lane = Lane
  { conversationId :: !(DeclarationCoordinate "conversation"),
    agent :: !AgentName,
    scope :: !LaneScope,
    epoch :: !Int
  }

-- | The identity decides who owns a conversation that predates lanes: its scope is
-- compared with the scope of the conversation's Kioku session.
claimLane :: (Store :> es, IOE :> es) => DeclarationCoordinate "conversation" -> AgentName -> ResolvedAgentIdentity -> Eff es (Either LaneBusy Lane)
```

`Shikigami.Agent.Conversation` keeps the name the workflow specification declares, with a
new argument:

```haskell
conversationWorkflowId :: Lane -> WorkflowId
```

In `Shikigami.Agent.Conversation.Round`:

```haskell
data WakeDecision = WakesGranted !(NonEmpty AgentName) | WakeLimitReached | NoWakes
reserveWakes :: WakeLimit -> Lane -> InboundMessage -> Speaker -> [Peer] -> UTCTime -> Tx.Transaction WakeDecision
```

`reserveWakes` decides whether the reply opens a round from the `Speaker`, the message's id
and its `occurredAt`, as M3 describes. Its last argument is the time stored with the
decision. `WakesGranted` carries the names stored with the decision, which on a repeated
attempt are the names of the first one.

In the Danwa pack, the adapter and the `ThreadReader` call `Danwa.Client`:
`joinConversation`, `postMessage` and `replyToMessage` with `operationKey` set,
`addMessageEmbellishment` with kind `mention` and `agentParticipantId` in the payload, and
`listMessages` with `last`. The rest of this paragraph applies only if plan 180 gave up its
pin raise. Then `DanwaPack.Output.Wire` owns the join, keyed post and mention requests
and the read of a conversation's messages. Their JSON must match Danwa's
`JoinConversationRequest`, `PostMessageRequest` (`author`, `content`, `operationKey`),
`AddMessageEmbellishmentRequest` and the page of `MessageView` that
`GET /conversations/{conversationId}/messages` returns. The mention route is
`/conversations/{conversationId}/messages/{messageId}/embellishments`; the pinned client
still calls an older route. An operation key is at most 128 characters. Leave
`mentionTargets` out of the post: it makes Danwa record a different kind of mention, which
does not produce the addressed event. `DanwaPack.Conversation` exports the `ThreadReader`
built on that read.

Commits follow Conventional Commits and end with:

```text
MasterPlan: docs/masterplans/32-let-agents-hold-peer-conversations-through-danwa-without-kikan.md
ExecPlan: docs/plans/178-let-agents-hold-bounded-peer-conversations-through-danwa.md
Intention: intention_01mb3y4ymheeva8fwnq3r6k1fc
```


Revision, 2026-12-30: adopted into MasterPlan 32 so that peer conversations do not depend on
Kikan. Danwa code now lives in the packages plans 179 and 180 create, and the reply-author fix
moved to plan 180.

Revision, 2026-12-30: reviewed against Shikigami and Danwa's source before implementation.
M3 now gives every turn the recent thread, identifies a round by the message that opened
it, builds the operation key from the post, and joins a participant only when needed. M1
says why a single agent needs the setting. The live run uses its own topic, measures each
hop, and names the Kikan stack as the one thing that may need the user.

Revision, 2026-12-30: reviewed again, against Shikigami at `a3f619f2` and Danwa at
`b71cc77`. The plan now calls Danwa's client, which plan 180 raises, and keeps hand-written
requests as a fallback. M1 creates the example agents its live run loads. M2 keeps the
workflow id function's name and finds an older conversation's owner from its session's
scope. M3 has Danwa's actual answers for a repeated join, a stale view and a reused key,
reads the thread with `last`, stores the names a wake was granted for, and extends the test
stub so that a missing join fails. M4 no longer promises a scheduled agent in the standalone
distribution and registers its command in the API baseline. The run steps configure Danwa's
worker through its environment and create the database with exact commands.
