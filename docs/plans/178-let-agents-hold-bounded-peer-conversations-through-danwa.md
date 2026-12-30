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
and forth. Each agent posts under its own name. The exchange stops by itself after a
configured number of wake-ups, and any message from a person starts a fresh allowance.

The operator writes two ordinary agent declarations and one setting that names each agent's
Danwa participant and whom it may address. To see it working, post one message in Danwa,
read the thread, and run `shikigami-danwa admin conversations show <conversation-id>`.
Nothing here needs Kikan. The Kikan distribution gets the same behavior from the same package.

Today agents can delegate (a parent starts a child and gets one result) or coordinate
workers (one owner drives the others). Neither is a conversation between peers.


## Progress

- [ ] M1. With two agents loaded, only the one that was addressed runs and replies.
- [ ] M2. Two agents addressed in the same conversation each keep their own session, turns and reply.
- [ ] M3. An agent's reply can address a permitted peer, the peer answers, and the exchange stops at the wake limit.
- [ ] M4. An agent can open a thread to a peer, an operator can inspect the exchange, and the live walkthrough and guides are published.


## Surprises & Discoveries

These were found by reading both code bases while the plan was written.

- Shikigami pins Danwa's client at `301bc1b` (2026-06-24), 166 commits behind. The current
  `danwa-core` requires `keiro ^>=0.26`, and Shikigami uses 0.29, so the pin cannot simply
  be raised.
- The conversation workflow id, the session index and the reply's delivery id are built
  from the conversation (and message) but not the agent. Two agents in one conversation
  would share a journal, and two replies to one message could be treated as one.
- An addressed message is matched on event type alone, so every agent that declares the
  event runs, whichever participant was addressed.


## Decision Log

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
  Date: 2026-12-30
- Decision: Support Danwa's standalone mode only. Verified (Meibo) mode is out of scope.
  Rationale: In that mode Danwa binds a participant to the authenticated caller, so each
  agent needs its own credential. Shikigami holds one Danwa token. Per-agent credentials
  need a separate plan.
  Date: 2026-12-30

- Decision: Build on plans 179 and 180 and leave the reply's author to plan 180.
  Rationale: The user asked for peer conversations that do not depend on Kikan, and a single
  agent needs the author fix before peers matter.
  Date: 2026-12-30


## Outcomes & Retrospective

(To be filled during and after implementation.)


## Context and Orientation

Two plans must be complete first.
[Plan 179](179-move-danwa-and-the-kafka-intake-out-of-the-kikan-binding.md) creates
`packs/danwa-pack`, which holds everything that knows Danwa's API, and `packs/kafka-intake`,
which holds the Kafka consumers. [Plan 180](180-run-a-danwa-agent-without-kikan.md) creates
`packs/danwa-distribution`, the executables that run Danwa agents without Kikan, and makes each
reply's author the participant that was addressed.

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
this event, so this plan adds the mention annotation explicitly.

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
`kikan-output-helpers`. A new field needs a Decision Log entry here and a re-pin.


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

In `prepareEventHits`, when the channel has a directory, keep only the agent whose
participant is the message's `agentParticipantId`, and drop a message an agent addressed to
itself. Log each drop as `events.addressee.unmatched` with ids only. Without the setting,
matching stays as it is.

A post that is not a reply uses the delivering agent's participant from the directory as its
author, and joins it to the new thread. Without an entry it uses
`sinks.danwa.agent_participant`, as today.


### Milestone 2: one lane per agent

At the end of this milestone, two agents can work in one conversation without sharing any
state, and conversations that already exist continue unchanged.

Add a migration with `just new-migration name=conversation-lanes` that creates
`shikigami.conversation_lanes`, keyed by `(conversation_id, agent_name)`. Its `scope` column
is `conversation` or `agent`, and a partial unique index allows one `conversation` lane per
conversation. It also holds `session_id` and `epoch` for `agent` lanes. A `conversation`
lane keeps using its row in `conversation_sessions`.

Claim a lane in one transaction before the workflow id is computed. An existing lane is
returned as it is. If the conversation has a session row but no lane, it predates this
change: read the owning agent from that session, give it the `conversation` lane, and give
anyone else an `agent` lane. With neither, the first claimant gets the `conversation` lane.
If a workflow instance exists but its session row does not yet, return `ConversationBusy`
so the queue delivers the message again.

Replace `conversationWorkflowId :: Int -> InboundMessage -> WorkflowId` with a function of
the lane. An `agent` lane's id is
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
decides. If it reports a breaking change, stop and follow `docs/workflow-versioning.md`.


### Milestone 3: agents address each other, within a limit

At the end of this milestone, a mention of `planner` can lead to an exchange with
`researcher` that ends on its own.

Give the behavior what it needs to take part. When a directory is present, extend
`behaviorPayload` in `Conversation.hs` with `from`, either `{"kind":"agent","name":…}` or
`{"kind":"person"}`, and `mayAddress`, a list of names. Omit both otherwise. Anyone not in
the directory counts as a person, so agents from other deployments must be listed.

Parse the reply with `addressedPeers`. Only a line that begins with `@` and an exact agent
name counts, and lines inside fenced code blocks are ignored. Names outside `mayAddress`
are left as plain text and logged.

Add a migration for two tables. `shikigami.conversation_rounds` holds the current round
number and wakes used, one row per conversation. `shikigami.conversation_round_replies` is
keyed by `(conversation_id, message_id, agent_name)` and holds the round, the wakes and the
decision. Inside `record-assistant-and-reply`, before preparing the outbox row, reserve the
wakes: lock the round row, start a new round if the message came from a person, and grant
all of the reply's wakes or none. A repeated attempt finds its stored decision and returns
it. A granted reply carries the peers' participants in a new optional `mentions` field of
`DanwaConversationOutput`; stored outputs without it decode as before. A refused reply is posted
without them, and `conversation.peer_limit_reached` is logged.

Extend the Danwa adapter for a post with mentions. Join the author and each peer as type
`agent`, and treat 409 and 422 as "already has a membership record". Post with an operation
key, a client-chosen value Danwa uses to return the original message on a retry. Derive it
from the outbox message id. Then add one mention per peer to the returned message. A crash
at any point is safe to retry, because the post returns the same message and Danwa publishes
one event per message and participant. Danwa updates its membership view asynchronously, so
a 422 on a post straight after a successful join is a retryable failure. Posts without
mentions keep today's unkeyed route.

Add a counter `shikigami.conversation.peer_wakes` with a `decision` label to
`shikigami-core/src/Shikigami/Telemetry/Metrics.hs`. Do not label it with ids.


### Milestone 4: start a thread, inspect it, document it

At the end of this milestone, a scheduled or directly requested agent can open a thread to a
peer, and an operator can explain why an exchange stopped.

When an agent with a `danwa.conversation` output opens a fresh thread, apply
`addressedPeers` to the post in the adapter and use the keyed route from M3. The opening
post is outside the round limit, but it can wake only the peers in `mayAddress`. The peers'
replies are counted.

Add the administration command `conversations show <conversation-id> [--json]` under
`shikigami-server/src/Shikigami/Server/Command/`. Print the lanes with their workflow ids
and epochs, the round, the wakes used and the latest 20 decisions. Read with a statement
timeout, take no locks and print no message text.

Add two example agents and their skills under `packs/danwa-distribution/agents/peers/`. Extend
`docs/user/danwa-agents.md`, which plan 180 wrote, and update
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
just api-baseline
```

For the live check, confirm the shared broker first. It is managed globally; do not start
another on the same port.

```bash
rpk cluster info --brokers 127.0.0.1:9092
```

Then start Danwa from its own checkout (`mori path mori://shinzui/danwa`), following the
Quick start in its `README.md` for the database. Use a disposable database. Run the server
and the worker in separate terminals:

```bash
DANWA_HTTP_PORT=8080 cabal run danwa-server
```

```bash
export DANWA_INTEGRATION_EVENTS_ENABLED=true
export DANWA_INTEGRATION_CONFIG=./danwa-integration.dhall
cabal run danwa-workers:danwa-worker -fkafka
```

In Shikigami, use a disposable migrated database and save the setting from M1 as `peers.json`.
Set these in every terminal:

```bash
export PG_CONNECTION_STRING="postgresql://localhost/shikigami_peers_demo"
export SHIKIGAMI_SINKS_DANWA_BASE_URL=http://localhost:8080
export SHIKIGAMI_SINKS_DANWA_PEERS="$(cat peers.json)"
```

Allow both agents to post, then start the consumer and the worker:

```bash
cabal run shikigami-danwa -- admin grants grant planner danwa.conversation --by operator
cabal run shikigami-danwa -- admin grants grant researcher danwa.conversation --by operator
cabal run shikigami-danwa-consume-events -- --agents packs/danwa-distribution/agents/peers \
  --broker 127.0.0.1:9092 --topic danwa.message-addressed.v1 --group shikigami-peers-demo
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

Read the thread and the exchange:

```bash
curl -s "$D/conversations/$C/messages" | jq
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
continues under its old workflow id for its original agent. An idle timeout in one lane
leaves the other running. Check that the two-agent test fails on the code before this
milestone. `just keiro-gate` reports no breaking change.

M3 is accepted when a deterministic test, using two fixture agents that always address each
other, stops after exactly `wakeLimit` wakes and posts the last reply without a mention. A
person's message then allows a new round. Running the step again after a crash between the
reservation and the outbox write uses no second wake. Adapter tests stop after the join,
after the post and after the mention, and each retry leaves one message. An unlisted name
wakes nobody. Repeat the live run and expect the alternating thread, with both participants
as authors.

M4 is accepted when one directly enqueued run opens a thread and the peer answers in it,
`conversations show` matches the thread, the same declarations and setting complete one
exchange in the Kikan distribution under its own authority, and `just api-baseline`,
`just user-docs-validate` and `just capabilities-validate` pass. The example agents call a
model, so the live runs need a provider key. Record the live transcript in
`docs/evidence/plan-178/`, without message text from private conversations.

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
Stop only the processes you started, by their saved process ids.


## Interfaces and Dependencies

Requires plans 179 and 180 complete, except M2, which is kernel work that depends on neither.
No new library is needed. The work uses the pinned Danwa client for its existing calls and
`servant-client` for the new ones.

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

data ProposedAddress = Permitted !Peer | NotPermitted !AgentName
addressedPeers :: PeerDirectory -> AgentName -> Text -> [ProposedAddress]
```

In `Shikigami.Agent.Conversation.Channel`, the first constructor keeps its exact fields:

```haskell
data ConversationChannel
  = ConversationChannel {name, eventType, decodeMessage, replyOutput}   -- unchanged
  | ConversationChannelWithPeers
      { name, eventType, decodeMessage, replyOutput,                    -- same types
        peerDirectory :: !(PackSettings -> Either Text (Maybe PeerDirectory)),
        peerReplyOutput :: !(InboundMessage -> NonEmpty Peer -> OutputDecl)
      }

channelPeers :: PackSettings -> ConversationChannel -> Either Text (Maybe PeerDirectory)
```

`channelPeers` returns `Right Nothing` for the first constructor. Callers use it and not the
partial field.

In `Shikigami.Agent.Conversation.Lane`:

```haskell
data LaneScope = ConversationLane | AgentLane
data Lane = Lane
  { conversationId :: !(DeclarationCoordinate "conversation"),
    agent :: !AgentName,
    scope :: !LaneScope,
    epoch :: !Int
  }

claimLane :: (Store :> es, IOE :> es) => DeclarationCoordinate "conversation" -> AgentName -> ResolvedAgentIdentity -> Eff es (Either LaneBusy Lane)
laneWorkflowId :: Lane -> WorkflowId
```

In `Shikigami.Agent.Conversation.Round`:

```haskell
data WakeDecision = WakesGranted | WakeLimitReached | NoWakes
reserveWakes :: WakeLimit -> Lane -> InboundMessage -> Speaker -> [Peer] -> UTCTime -> Tx.Transaction WakeDecision
```

In the Danwa pack, `DanwaPack.Output.Wire` owns the join, keyed post and
mention requests. Their JSON must match Danwa's `JoinConversationRequest`,
`PostMessageRequest` (`author`, `content`, `operationKey`) and
`AddMessageEmbellishmentRequest`. The mention route is
`/conversations/{conversationId}/messages/{messageId}/embellishments`; the pinned client
still calls an older route. An operation key is at most 128 characters.

Commits follow Conventional Commits and end with:

```text
MasterPlan: docs/masterplans/32-let-agents-hold-peer-conversations-through-danwa-without-kikan.md
ExecPlan: docs/plans/178-let-agents-hold-bounded-peer-conversations-through-danwa.md
Intention: intention_01mb3y4ymheeva8fwnq3r6k1fc
```


Revision, 2026-12-30: adopted into MasterPlan 32 so that peer conversations do not depend on
Kikan. Danwa code now lives in the packages plans 179 and 180 create, and the reply-author fix
moved to plan 180.
