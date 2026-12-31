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
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-31T01:13:03Z
      mode: "update"
      note: "Second source review: EP-2 raises the Danwa pin, wire contract corrected, baseline ownership named, no standalone scheduler"
    - model: "claude-opus-5-6"
      harness: "claude-code"
      at: 2026-12-31T01:25:53Z
      mode: "implement"
      note: "Coordinate EP-1 to EP-3"
    - model: "claude-opus-5-6"
      harness: "claude-code"
      at: 2026-12-31T05:26:21Z
      mode: "update"
      note: "Closed; the Kikan run moved to its own plan"
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-31T15:08:06Z
      mode: "update"
      note: "Keep workflow conversations after comparing Danwa timeline membership, peer wakes and reply threads"
  reviews:
    - model: "claude-fable-5-2"
      harness: "claude-code"
      at: 2026-12-31T01:13:03Z
      verdict: "changes-requested"
      note: "Split and order sound; Danwa pin premise outdated, wire contract wrong in three places, no owner for new baseline surfaces; applied in the same day's update"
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

Use one ordinary Danwa workflow conversation per independent discussion. A person and both
agents can join it. Even when people reply under different messages, the agents share one
view of recent messages and one wake allowance per round.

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
| 1 | Move Danwa and the Kafka intake out of the Kikan binding | docs/plans/179-move-danwa-and-the-kafka-intake-out-of-the-kikan-binding.md | None | None | Complete |
| 2 | Run a Danwa agent without Kikan | docs/plans/180-run-a-danwa-agent-without-kikan.md | EP-1 | None | Complete |
| 3 | Let agents hold bounded peer conversations through Danwa | docs/plans/178-let-agents-hold-bounded-peer-conversations-through-danwa.md | EP-1 and EP-2 for M1, M3 and M4; none for M2 | None | Complete |


## Dependency Graph

Work runs in registry order. EP-2 needs the packages EP-1 creates, because its executables
must link no Kikan code. EP-3 needs EP-1 for the same files and EP-2 for two things: replies
authored by a real Danwa participant, and a distribution to run its live checks in.

EP-3's second milestone, separate turns for each agent in one conversation, is kernel work
that touches nothing in EP-1 or EP-2. It may be done early if the other plans are blocked.
The registry records this by milestone: EP-3's M1, M3 and M4 need EP-1 and EP-2 complete,
and its M2 needs neither.

Start EP-3's first milestone as soon as EP-2 is complete. It binds each agent to its Danwa
participant, which removes the limit EP-2 leaves (see Participant binding below).

When planning began Shikigami pinned Danwa's client at `301bc1b` and newer Danwa code
needed an older Keiro. On 2026-12-30 Danwa aligned its dependencies with Shikigami's `cabal.project` in
`mori://shinzui/danwa/plans/45-upgrade-danwa-to-the-keiro-0-29-cohort`.

EP-2 raised the pin to `b71cc77` alongside the author fix. The client requires a participant
id for the author. EP-3 used that client to join a participant, post with an operation key,
add a mention and read a conversation.


## Integration Points

**The Danwa pack** (`packs/danwa-pack`). EP-1 creates it and owns its module layout, setting
keys and `danwaPack` value. EP-2 adds an authority, raises the Danwa client pin and changes
who authors a post. EP-3 adds the peer setting, the second channel constructor and posts
with mentions.

**The Danwa client pin.** EP-2 owns the `danwa` `source-repository-package` in `cabal.project`
and the four `danwa-*` entries in `nix/qualification/cohort.json`. EP-3 uses the same pin.

**`DanwaConversationOutput`**, the typed configuration of the `danwa.conversation` output.
EP-1 moves it unchanged. EP-2 adds an optional `author`. EP-3 adds an optional `mentions`.
Older JSON must keep decoding after each step. The Kikan binding re-exports the type, so each
new field also changes the provisional surface `kikan-output-helpers`.

**The Kafka intake** (`packs/kafka-intake`). EP-1 creates it with both consumer roles, named
by the caller. EP-2 uses the event role. EP-3 changes which agents an event selects, in the
kernel's `Shikigami.Trigger.Intake`, and passes the resolved peer directory through the role.

**The API baseline** (`api-baseline/surfaces.dhall`). ADR-133 has the plan that ships a
public surface register it, in report mode, in the same commit. EP-1 registers the Danwa
pack's typed outputs and its Dhall helpers, and re-pins `kernel-ports` for the one export it
adds to the kernel. EP-2 and EP-3 re-pin `kikan-output-helpers` and the Danwa pack's surface
for each field they add. EP-3 also adds its peer module to `pack-service-ports` and its
administration command to the verbs of `cli-shikigami`.

**Authority.** Kikan keeps its Kikan-En mapping for `danwa.conversation` throughout. EP-2's
authority is registered only by the standalone distribution, so a Kikan deployment cannot
select it. EP-2 adds a test to the Kikan distribution's suite that says so.

**Participant binding**, the record of which Danwa participant an agent is. EP-2 does not
have one. It runs every loaded agent that declares the event and signs the reply as
whichever participant was mentioned. A deployment on EP-2 alone must therefore load one
Danwa agent and read a topic that carries mentions of that agent only. Otherwise it answers
mentions meant for others, under their names. EP-2 states this limit in its guide. EP-3's
first milestone adds the binding in `sinks.danwa.peers` and removes the limit, and a
deployment with a single agent should set it too.

**Danwa's wire contract.** These facts were checked in Danwa's source at commit `b71cc77`,
and both plans rely on them:

- A post's `author` is decoded as a `part_` TypeID. Anything else gets HTTP 400
  `invalid_request_body`, which does not say which field was wrong. A valid id that is not
  an active member gets 422 `participant_not_active`.
- Only a `mention` embellishment on a message, with `agentParticipantId` in its payload,
  leads to `danwa.message-addressed-to-agent`. The newer `mentionTargets` field and
  `/mentions` route lead to a different event that carries no message text.
- Danwa publishes one such event per message and participant. It decides whether the
  recipient qualifies from the membership recorded before the mention, and drops the mention
  without an error if the recipient had not joined as type `agent` by then.
- Joining a participant that is already a member gets 422 `command_rejected`, never 409. A
  participant that has left cannot join again under the same id.
- A post with an `operationKey` returns the first message when it is repeated with the same
  content, and 409 `operation_key_conflict` when the content differs. The key is scoped to
  the author, not the conversation. Danwa accepts a keyed post only in an ordinary root
  conversation, which a thread that Shikigami opens is.
- A post waits up to 5 seconds for Danwa's view of membership to catch up, so a post
  straight after a join is not refused as stale. If Danwa's worker is down or behind, the
  post gets 503 `projection_timeout`.
- `GET /conversations/{id}/messages?last=N` returns the latest N messages, at most 100,
  oldest first, as `edges[].node`. Replies and deleted messages are included.
- The event's `occurredAt` is the time the mention was added, not the time of the message.
- Danwa's worker loads `./danwa-integration.dhall` from its working directory when
  `DANWA_INTEGRATION_CONFIG` is not set. The checked-in file names the default topic.
  `DANWA_INTEGRATION_BROKERS` and `DANWA_INTEGRATION_TOPIC` override it.

EP-2 owns the test stub that applies the first rule. EP-3 extends the stub with membership,
operation keys, mentions and the message list, and makes it drop a mention as Danwa does, so
that a missing join fails a test.

**Conversation scope.** Danwa now uses `ConversationId` for the timeline of any discussion.
The [Danwa client](../../packs/danwa-pack/src/DanwaPack/Output/Client.hs) opens a root
[workflow conversation](mori://shinzui/danwa/okf/capabilities/concepts/CAP-1) with
`kind = "thread"`. The declared `topic` supplies text for the opening message. Replies target
the message they answer. As [ADR-158](../adr/0158-each-agent-has-its-own-lane-in-a-conversation-and-a-person-bounds-how-often-agents-wake-each-other.md)
explains, the kernel scopes lanes, recent context and the current round to the conversation. Danwa's
[reply threads](mori://shinzui/danwa/okf/capabilities/concepts/CAP-3) group messages under
a root within that timeline. They create no separate session or wake allowance here.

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
its disposable Danwa at it through the two environment variables above and deletes it
afterwards. Each plan confirms that its first event arrived on its own topic before it posts
more. EP-3's example agents call a model, so its live runs need a provider key.

**ADRs.** EP-1 records that Danwa is a pack which Kikan composes. EP-2 records how a
standalone deployment authorizes a post. EP-3 records per-agent turns and the wake limit.


## Progress

Complete on 2026-12-30. All three plans are done, and two agents hold a bounded exchange live
from the standalone distribution ([transcript](../evidence/plan-178/two-agents.md)).

One check was moved out and has not been run: the same exchange in the Kikan distribution. It is
[plan 184](../plans/184-run-the-peer-agents-in-the-kikan-distribution.md), outside this MasterPlan.


## Surprises & Discoveries

On 2026-12-31 we compared the live run at `b71cc77` with Danwa source at `60038ae`.
Danwa now accepts keyed posts across timeline shapes. Posting successfully does not
establish that a peer will wake. The [addressed-message worker](mori://shinzui/danwa/okf/capabilities/concepts/CAP-8)
checks the recipient's own conversation membership at the mention. The
[event decoder](../../packs/danwa-pack/src/DanwaPack/Conversation.hs) receives the
conversation id and immediate parent, with no timeline shape or thread root. A mention of
a joined agent in a private channel can reach this same consumer. Intake cannot distinguish
it from a workflow conversation by the event alone.

Found while implementing:

- Danwa's client refuses the empty answer Danwa's server gives to a join
  ([FRIC-170](../friction-log/170-danwa-s-typed-client-refuses-danwa-s-own-204-answers.md)).
  EP-2 handles it in the Danwa pack, and EP-3's joins go through the same function.
- The package boundary test missed dependencies declared in a shared Cabal stanza. EP-1
  fixed it, so its rules now hold for the packages EP-2 added.
- A hop between two agents takes about seven seconds besides the model, not the two to four
  EP-3 expected. Five are the durable execution of a skill, which every skill turn uses
  ([FRIC-173](../friction-log/173-a-skill-turn-spends-five-one-second-resume-passes-besides-its-model-call.md)).
- Two mistakes passed review and tests and showed up only in live runs: turn ids that collided
  between agents, and an example topic with a space.
- By default one worker makes one model call at a time, so a slow call delays every conversation
  it serves. With three exchanges at once, and two calls that hung for 30 seconds, a hop took
  12 to 67 seconds.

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

A second review on 2026-12-30 read Shikigami at `a3f619f2` and Danwa at `b71cc77`. These
are also unchecked against a running system.

- Danwa moved to Keiro 0.29 that day (`85a725a`), eight commits after the revision the first
  review read. The reason all three plans gave for keeping the old client pin is gone, and
  Danwa's bounds now match Shikigami's `cabal.project` exactly.
- `shikigami.conversation_sessions` has no agent column. EP-3 planned to read the owner of
  an older conversation from that row. The owner can be read from the scope of the Kioku
  session the row points to.
- The checked workflow specification names the function that builds a conversation's
  workflow id (`id from input via conversationWorkflowId` in
  `domain/shikigami/conversation.keiro`). EP-3 planned to replace it with a function of
  another name, which the workflow gate would have seen as a changed specification.
- `renderApprovalMessage` moves into `Shikigami.Approval.Channel`, which belongs to the
  surface `kernel-ports`. EP-1 named `pack-service-ports`.
- Danwa answers a repeated join with 422 `command_rejected`, and EP-3 expected 409. A post
  after a join waits for Danwa's membership view, so the 422 EP-3 planned to retry there
  does not occur. The signal to retry is 503 `projection_timeout`.
- Danwa's worker loads the checked-in `danwa-integration.dhall` from its working directory
  by itself. The run steps avoided the shared topic only because they set
  `DANWA_INTEGRATION_CONFIG`. Their stated fallback, two environment variables, is the
  simpler way and takes precedence over that file.
- EP-3's live runs for its first and third milestones loaded example agents that its fourth
  milestone created.
- The standalone distribution has no scheduler role, and EP-3 promised that a scheduled
  agent could open a thread.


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
- Decision: Raise the Danwa client pin in EP-2's second milestone, and have EP-3 call
  Danwa's client for the requests it adds.
  Rationale: Danwa now builds on Shikigami's Keiro, so nothing blocks the raise. EP-1 must
  change only imports, and the newer client changes types. EP-2 is the first plan to send
  a request to a current server, and the typed author makes its fix a compile-time matter.
  Doing it there also spares EP-3 four hand-written request types that could drift from
  Danwa's. EP-2 reverts the raise if it would change a version `cabal.project` already
  constrains.
  Date: 2026-12-30
- Decision: The plan that ships a public surface registers it in the API baseline.
  Rationale: ADR-133 requires it. Without an owner named here, each plan could assume
  another had done it.
  Date: 2026-12-30
- Decision: Do not add a scheduler role to the standalone distribution in this initiative.
  Rationale: The vision needs an agent that answers a mention and an agent that addresses a
  peer. EP-3 shows an agent opening a thread with a direct run. A scheduled agent can open
  one wherever a scheduler role already runs, which is the Kikan distribution. A standalone
  scheduler is one more executable to operate and can follow real use.
  Date: 2026-12-30
- Decision: Close this MasterPlan without a run in the Kikan distribution, and give that run its
  own [plan 184](../plans/184-run-the-peer-agents-in-the-kikan-distribution.md).
  Rationale: The user decided this on 2026-12-30. The vision is peer conversations without Kikan,
  and that is shown. The run needs services that only the user can provide.
  Date: 2026-12-30
- On 2026-12-31 we kept ordinary workflow conversations for peer exchanges. They support
  the person and both agents joining on demand. A shared room would mix unrelated questions
  in the context and charge their replies against one current round. Revisit this when
  agents need to work in an existing room or follow independent reply threads. First prove
  that a mention wakes only the intended member and that two simultaneous discussions
  keep separate context and wake counts. A client upgrade alone cannot provide that isolation.


## Outcomes & Retrospective

As of 2026-12-30 the vision holds on the standalone distribution, with a real model. A
person mentions one agent in Danwa, that agent asks another in the same thread, and the
exchange ends by itself or at a limit the operator set. No Kikan package or service is involved.
The Kikan distribution composes the same packages and accepts the same setting, but no
conversation has run there. That is [plan 184](../plans/184-run-the-peer-agents-in-the-kikan-distribution.md).

Moving that run showed a gap in the planning. EP-3 assumed that the same declarations would work
under Kikan-En. They would not: Kikan-En refuses agents without an `agent_` identity, and needs a
grant for each agent on each thread, which none of its routes writes. Reading Kikan-En's source
when EP-3 was written, as was done for Danwa, would have found this.

The three-plan split held. EP-1 moved code without changing behavior, EP-2 made a first real
reply possible and exposed Danwa's rules, and EP-3 could then build on a known wire contract.
Reading Danwa's source first paid off: every rule EP-3 relied on matched the running server.
The remaining surprises were on Shikigami's side.

Durable decisions are in ADR-156 (packages), ADR-157 (the standalone authority) and ADR-158
(lanes and the wake limit). FRIC-170 to FRIC-173 stay `logged`; FRIC-170 is for Danwa to fix.


Revision, 2026-12-30: reviewed the architecture against Shikigami and Danwa's source before
implementation. The three-plan split and its order stand. EP-3 gained thread context for each
turn, a corrected round rule, a de-duplication key the adapter can compute and fewer Danwa
calls a hop. EP-2 gained a stated limit on which mentions it answers. Both now run their live
checks on a topic of their own.

Revision, 2026-12-30: reviewed all three child plans against Shikigami at `a3f619f2` and
Danwa at `b71cc77`. The split and its order stand. Danwa moved to Keiro 0.29 between the two
reviews, so EP-2 now raises the client pin and EP-3 uses Danwa's client. The wire contract
above was corrected and extended. EP-1 names the right baseline surface and registers the
new ones. EP-3 keeps the workflow id function's name, finds an older conversation's owner
from its session, creates its example agents before the first live run that loads them,
and no longer promises a scheduled agent in the standalone distribution. The run steps in
EP-2 and EP-3 configure Danwa's worker through its environment and create Shikigami's
database with exact commands.

On 2026-12-31 we reviewed Danwa's new timeline model and clarified the scope of EP-3.
All three plans remain complete. The live evidence covers `b71cc77` only. We reviewed
`60038ae` in source and left the client pin unchanged.
