---
id: 32
slug: let-agents-hold-peer-conversations-through-danwa-without-kikan
title: "Let agents hold peer conversations through Danwa without Kikan"
kind: master-plan
created_at: 2026-12-30T17:05:51Z
intention: "intention_01mb3y4ymheeva8fwnq3r6k1fc"
provenance:
  created_by:
    model: "claude-opus-5-6"
    harness: "claude-code"
    at: 2026-12-30T17:05:51Z
  revisions:
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-30T17:27:01Z
      mode: "update"
      note: "Architecture review before implementation: thread context, round rule, fewer Danwa calls, EP-2 mention limit, isolated live topic"
---

# Let agents hold peer conversations through Danwa without Kikan

This MasterPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.


## Vision & Scope

When this initiative is complete, Shikigami agents can hold a bounded conversation with each
other in a Danwa thread, and none of it needs Kikan. Danwa is the conversation service in
`mori://shinzui/danwa`. Kikan is the organizational platform whose services Shikigami reaches
through `packs/kikan-shikigami-binding`.

An operator with Danwa, a Kafka-compatible broker and PostgreSQL can run
`shikigami-danwa-worker` and `shikigami-danwa-consume-events`, mention an agent in a thread
and read its reply under the agent's own name. With one more setting, that agent can address
a permitted peer, the peer answers, and the exchange stops at a limit. The Kikan distribution
includes the same Danwa package and keeps its commands, settings, output kinds and
authorization.

The exchange must also be efficient, which here means three things. A message from one agent
to another crosses Danwa once and starts exactly one agent. The agent that wakes reads the
recent thread, so it does not spend part of its limited allowance asking what was said.
The path between two agents adds a few seconds, which the live runs measure.

Out of scope: a conversation channel with no outside service, Danwa's verified (Meibo) mode
with several agents, messaging between different agent runtimes, objectives shared between
peers, and Nix packages for the new executables.


## Decomposition Strategy

There are three outcomes that can each be checked alone. EP-1 changes where code lives and
nothing else, so its proof is that Kikan behaves as before. EP-2 proves that one agent can
reply through Danwa with no Kikan code linked. EP-3 adds the peer behavior on top.

Moving the code first avoids building the peer features in the Kikan binding and moving them
later. EP-2 comes before the peer work because it is the shortest path to real use, and it
answers an open question: from reading both code bases, a current Danwa server probably
refuses every reply Shikigami sends today.

One combined plan was rejected. It would mix a move that must change nothing with new
behavior, which makes a regression hard to place. A separate plan for the Kafka consumer was
rejected too: the consumer moves for the same reason and is proved by the same checks.

These decisions shape the split:

- [ADR-131](../adr/0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md)
  keeps service code out of the kernel and lists Danwa as a Kikan service. The first half
  stays. EP-1 amends the second.
- [ADR-129](../adr/0129-the-kernel-owns-primitives-and-use-cases-ship-as-declarations-or-packs.md)
  and [ADR-135](../adr/0135-machine-daemons-ship-as-a-pack-behind-a-kernel-workspace-site-port.md)
  give the pattern to copy: a pack, its own small distribution, and Kikan composing the pack.
- [ADR-123](../adr/0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md)
  and [ADR-124](../adr/0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md)
  require one authority to decide every output. The local-operator authority refuses any
  output that is not `local.*`, so EP-2 needs a small authority of its own.
- [ADR-133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
  pins the public surfaces that all three plans must respect.


## Exec-Plan Registry

| # | Title | Path | Hard Deps | Soft Deps | Status |
|---|-------|------|-----------|-----------|--------|
| 1 | Move Danwa and the Kafka intake out of the Kikan binding | docs/plans/179-move-danwa-and-the-kafka-intake-out-of-the-kikan-binding.md | None | None | Not Started |
| 2 | Run a Danwa agent without Kikan | docs/plans/180-run-a-danwa-agent-without-kikan.md | EP-1 | None | Not Started |
| 3 | Let agents hold bounded peer conversations through Danwa | docs/plans/178-let-agents-hold-bounded-peer-conversations-through-danwa.md | EP-1, EP-2 | None | Not Started |


## Dependency Graph

Work runs in registry order. EP-2 needs the packages EP-1 creates, because its executables
must link no Kikan code. EP-3 needs EP-1 for the same files and EP-2 for two things: replies
authored by a real Danwa participant, and a distribution to run its live checks in.

EP-3's second milestone, separate turns for each agent in one conversation, is kernel work
that touches nothing in EP-1 or EP-2. It may be done early if the other plans are blocked.

Start EP-3's first milestone as soon as EP-2 is complete. It binds each agent to its Danwa
participant, which removes the limit EP-2 leaves (see Participant binding below).

One thing outside this repository would simplify EP-3 but does not block it. Shikigami pins
Danwa's client 166 commits back, because current Danwa needs an older Keiro. Danwa's working
tree holds a draft plan to move to Keiro 0.29,
`mori://shinzui/danwa/plans/45-upgrade-danwa-to-the-keiro-0-29-cohort`, which was empty and
uncommitted on 2026-12-30. If it lands first, EP-3 may raise the pin and use Danwa's own
request types in place of the ones it would write. Do not wait for it.


## Integration Points

**The Danwa pack** (`packs/danwa-pack`). EP-1 creates it and owns its module layout, setting
keys and `danwaPack` value. EP-2 adds an authority and changes who authors a post. EP-3 adds
the peer setting, the second channel constructor and posts with mentions.

**`DanwaConversationOutput`**, the typed configuration of the `danwa.conversation` output.
EP-1 moves it unchanged. EP-2 adds an optional `author`. EP-3 adds an optional `mentions`.
Older JSON must keep decoding after each step. The Kikan binding re-exports the type, so each
new field also changes the provisional surface `kikan-output-helpers`.

**The Kafka intake** (`packs/kafka-intake`). EP-1 creates it with both consumer roles, named
by the caller. EP-2 uses the event role. EP-3 changes which agents an event selects, in the
kernel's `Shikigami.Trigger.Intake`, and passes the resolved peer directory through the role.

**Authority.** Kikan keeps its Kikan-En mapping for `danwa.conversation` throughout. EP-2's
authority is registered only by the standalone distribution, so a Kikan deployment cannot
select it.

**Participant binding**, the record of which Danwa participant an agent is. EP-2 does not
have one. It runs every loaded agent that declares the event and signs the reply as
whichever participant was mentioned. A deployment on EP-2 alone must therefore load one
Danwa agent and read a topic that carries mentions of that agent only. Otherwise it answers
mentions meant for others, under their names. EP-2 states this limit in its guide. EP-3's
first milestone adds the binding in `sinks.danwa.peers` and removes the limit, and a
deployment with a single agent should set it too.

**Danwa's wire contract.** These facts were checked in Danwa's source at commit `1cffc55`,
and both plans rely on them:

- A post's `author` is decoded as a `part_` TypeID. Anything else gets HTTP 400. A valid id
  that is not an active member gets 422 `participant_not_active`.
- Only a `mention` embellishment on a message, with `agentParticipantId` in its payload,
  leads to `danwa.message-addressed-to-agent`. The newer `mentionTargets` field and
  `/mentions` route lead to a different event that carries no message text.
- Danwa publishes one such event per message and participant. It drops the mention without
  an error if the recipient had not joined as type `agent` before the mention was recorded.
- A post with an `operationKey` returns the first message when it is repeated.

EP-2 owns the test stub that applies the first rule. EP-3 owns `DanwaPack.Output.Wire`, the
request types for the calls the pinned client cannot make.

**Thread context**, the recent messages of a conversation as an agent's turn sees them.
EP-3 owns it: the kernel defines `ThreadReader` beside the peer directory, the Danwa pack
implements it with one bounded read, and the conversation workflow calls it inside steps
that already exist. EP-2 does not read the thread.

**The path between two agents.** One hop runs from the moment a reply is stored to the
moment the addressed peer's turn starts. The reply waits for Shikigami's outbox publisher,
which polls every second. The adapter posts and adds the mention. Danwa's worker turns the
mention into an event, and its publisher sends it within a second. Shikigami's consumer
queues a job, and the worker's queue polls every second. Expect two to four seconds in all.
Two delays are much longer: Danwa waits 5 seconds when the mention arrives before its view
of the message, and Shikigami waits 60 seconds when a message reaches an agent that already
has one waiting. EP-2 records the delay for one agent, and EP-3 adds a metric and records
each hop.

**Live runs.** EP-2 and EP-3 both use the shared broker on `127.0.0.1:9092`. Other consumers
may read `danwa.message-addressed.v1` there, so each plan creates a topic of its own, points
its disposable Danwa at it and deletes it afterwards.

**ADRs.** EP-1 records that Danwa is a pack which Kikan composes. EP-2 records how a
standalone deployment authorizes a post. EP-3 records per-agent turns and the wake limit.


## Progress

No child plan has started. The final gate for the whole initiative is one two-agent exchange
run live from the standalone distribution, then the same declarations and peer setting
running in the Kikan distribution. EP-3 owns both runs.

The Kikan run is the one step that may need the user. It needs a reachable Kikan-En that
knows both agents, and a Danwa server in standalone mode, because verified mode is out of
scope. If that stack is not reachable when EP-3 gets there, finish everything else, record
the gate as open here and ask for it.


## Surprises & Discoveries

These were found on 2026-12-30 by reading Shikigami and Danwa at commit `1cffc55`, before
any child plan started. None has been checked against a running system yet.

- Danwa refuses today's replies before it looks at membership. It decodes `author` as a
  typed participant id, and Shikigami sends the agent's identity text. The default
  `part_shikigami` fails the same way. EP-2's first milestone confirms this live.
- An agent's turn sees only the messages addressed to that agent and its own replies
  (`behaviorPayload` and `loadTurns` in `shikigami-core/src/Shikigami/Agent/Conversation.hs`).
  With one set of turns per agent, a peer woken by `@researcher` would see that single
  message and nothing the person asked. EP-3 now gives each turn the recent thread.
- An output adapter is not told the outbox message id (`OutboxDelivery` in
  `shikigami-core/src/Shikigami/Sink/Types.hs`). EP-3 planned to derive Danwa's
  de-duplication key from it, and now derives the key from the post itself.
- Two agents answering the same person's message would each have started a new round and
  reset the wake count. EP-3 now identifies a round by the message that opened it.
- EP-3 planned to join the author and every peer before each post. Only a peer that has not
  yet spoken in the conversation needs it, so a steady exchange makes two calls a hop.
- Danwa's checked-in `danwa-integration.dhall` publishes to `danwa.message-addressed.v1` on
  the local broker, which is the shared one. The run steps in EP-2 and EP-3 used it as written.


## Decision Log

- Decision: Ship Danwa support as its own pack that Kikan composes.
  Rationale: The user asked for peer conversations that do not depend on Kikan. Danwa's code
  uses no Kikan service; it sits in the binding because ADR-131 grouped it there.
  Date: 2026-12-30
- Decision: Put sessions, limits and permissions in the kernel, and only Danwa's API and
  settings in the pack.
  Rationale: The conversation workflow is already a kernel primitive. Another channel could
  then reuse the peer rules.
  Date: 2026-12-30
- Decision: Adopt plan 178 as EP-3 and move its reply-author fix to EP-2.
  Rationale: A single agent needs that fix before peers matter, and it is the first thing a
  live run will show.
  Date: 2026-12-30
- Decision: Keep Danwa as the only path between two agents. Do not hand a message to a peer
  inside Shikigami.
  Rationale: A turn is identified by Danwa's message id, which exists only after the post.
  A local hand-off would need a second identity and its own de-duplication against the event
  that still arrives. The path through Danwa costs a few seconds, which is small beside a
  model call, and every message stays visible to people.
  Date: 2026-12-30
- Decision: Give each turn the recent thread, read from Danwa by the pack. This widens EP-3.
  Rationale: The allowance is six wakes by default. A peer that cannot see the person's
  question either guesses or spends a wake asking. One bounded read a turn is cheaper than
  either, and it also serves a person who joins late and addresses the other agent.
  Date: 2026-12-30
- Decision: Leave the participant binding in EP-3, and state EP-2's limit in its guide.
  Rationale: EP-2 is the shortest path to a real reply. The binding needs the kernel changes
  that EP-3's first milestone makes anyway, and moving them forward would put peer types in
  the single-agent plan.
  Date: 2026-12-30
- Decision: Live runs use a Kafka topic of their own on the shared broker.
  Rationale: A consumer in another deployment that reads the default topic would run its own
  agents on the demonstration's messages, and this one would run on theirs.
  Date: 2026-12-30


## Outcomes & Retrospective

(To be filled during and after implementation.)


Revision, 2026-12-30: reviewed the architecture against Shikigami and Danwa's source before
implementation. The three-plan split and its order stand. EP-3 gained thread context for each
turn, a corrected round rule, a de-duplication key the adapter can compute and fewer Danwa
calls a hop. EP-2 gained a stated limit on which mentions it answers. Both now run their live
checks on a topic of their own.
