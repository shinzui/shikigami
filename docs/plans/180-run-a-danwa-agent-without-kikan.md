---
id: 180
slug: run-a-danwa-agent-without-kikan
title: "Run a Danwa agent without Kikan"
kind: exec-plan
created_at: 2026-12-30T17:05:51Z
intention: "intention_01mb3y4ymheeva8fwnq3r6k1fc"
master_plan: "docs/masterplans/32-let-agents-hold-peer-conversations-through-danwa-without-kikan.md"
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

# Run a Danwa agent without Kikan

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

After this change, someone who runs Danwa but not Kikan can use Shikigami agents in Danwa
threads. Danwa is the conversation service in `mori://shinzui/danwa`. They start two
processes, mention an agent in a thread, and read its reply under that agent's own name.

To see it working, run `shikigami-danwa-consume-events` and `shikigami-danwa-worker`, post a
mention with `curl` and read the thread back. Neither executable links Kikan code. The same
author fix applies in the Kikan distribution.


## Progress

- [ ] M1. A standalone distribution takes a mention from a live Danwa server, runs the agent and is authorized to send the reply. What Danwa answers is recorded.
- [ ] M2. The reply appears in the live thread under the addressed agent's participant, and new threads work too.
- [ ] M3. The setup guide, ADR and live transcript are published.


## Surprises & Discoveries

These come from reading the code of both projects. M1 checks the first one live.

- A current Danwa server probably refuses Shikigami's replies. The adapter sends the agent's
  identity text as the author (`agent_…` or `shikigami.agent.v2.<uuid>`). Danwa accepts only a
  `part_<typeid>` that is an active member of the conversation. Existing tests use a stub
  server that accepts any author. Danwa at commit `1cffc55` decodes `author` as a typed
  participant id before it looks at membership, so expect HTTP 400 for the identity text and
  422 `participant_not_active` for a valid id that has not joined.
- Nothing ties an agent to a participant. Every loaded agent that declares the event runs for
  every mention on the topic, and after M2 it signs the reply as whichever participant was
  mentioned. With one agent and a topic that carries only its mentions this is correct.
  Otherwise the agent answers for participants that are not its own.
- The default of `sinks.danwa.agent_participant` is `part_shikigami`, which is not a valid
  Danwa id. Opening a new thread with the default would fail for the same reason.
- The `local-operator` authority cannot authorize these replies. It refuses every output
  whose kind does not start with `local.`.


## Decision Log

- Decision: Add an authority, `danwa-grants`, that allows Danwa posts and nothing else.
  Rationale: Shikigami needs one authority to decide every output, and the only service
  authority today is Kikan-En. The existing output grant still names which agents may post, so
  the operator makes one explicit decision for each agent.
  Date: 2026-12-30
- Decision: Register that authority only in the standalone distribution.
  Rationale: If the shared pack carried it, a Kikan deployment could select it and bypass
  Kikan-En.
  Date: 2026-12-30
- Decision: Author a reply as the participant that was addressed.
  Rationale: Danwa sends the event only when that participant is an active member, so it can
  always post. It needs no new setting.
  Date: 2026-12-30
- Decision: Keep `part_shikigami` as the default, and explain it when it is used.
  Rationale: Refusing it at startup would stop deployments that never open a Danwa thread.
  Date: 2026-12-30
- Decision: Do not tie agents to participants in this plan. State the limit in the guide.
  Rationale: Choosing the agent by the participant that was mentioned needs a change to how
  the kernel matches events, which the first milestone of
  [plan 178](178-let-agents-hold-bounded-peer-conversations-through-danwa.md) makes. One
  agent on its own topic works without it, and that is the shortest path to a real reply.
  Date: 2026-12-30
- Decision: Run the live check on a Kafka topic made for it.
  Rationale: The broker is shared. A consumer elsewhere that reads the default topic would
  run its own agents on this run's mentions, and this one would run on theirs.
  Date: 2026-12-30


## Outcomes & Retrospective

(To be filled during and after implementation.)


## Context and Orientation

[Plan 179](179-move-danwa-and-the-kafka-intake-out-of-the-kikan-binding.md) must be complete.
It creates the two packages this plan uses. `packs/danwa-pack` holds Danwa's output, channel,
approval channel and settings as one value, `danwaPack`. `packs/kafka-intake` holds the Kafka
consumer roles.

A *distribution* is a package of executables that passes a list of packs to Shikigami's entry
points. `packs/machine-distribution` is a small example, and `packs/kikan-shikigami/app/`
shows a worker, a consumer and the combined command.

In Danwa, a *participant* is a member of a conversation with an id such as
`part_01h455vb4pex5vsknk084sn02q`. A *mention* is an annotation that names an agent
participant on a message. Danwa then publishes `danwa.message-addressed-to-agent` to the Kafka
topic `danwa.message-addressed.v1`. The consumer queues a run, and the worker runs one
conversation turn and stores the reply in an *outbox*, a table whose rows are delivered at
least once. `DanwaPack.Output.Client` delivers it.

Two checks stand between the outbox and Danwa. The *output grant* is a row in
`shikigami.sink_grants` that lets one agent use one output kind; an operator adds it with
`admin grants grant`. The *authority* decides each action, and
`authorization.actions.mode` selects it from those the packs register. With no mode set,
everything is refused. The types are `AuthorityAdapter` in
`shikigami-core/src/Shikigami/Authority/Adapter.hs` and `Authority` in
`shikigami-core/src/Shikigami/Authority.hs`.

Relevant decisions:

- [ADR-123](../adr/0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md):
  one authority decides each outside action, and every decision is recorded.
- [ADR-124](../adr/0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md):
  `local-operator` covers work on the operator's own machine. This plan does not extend it.
- [ADR-22](../adr/0022-the-journal-ends-at-enqueue-and-receipts-own-delivery-truth.md):
  delivery may repeat after a crash.
- [ADR-131](../adr/0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md),
  as amended by plan 179: executables choose their services by composing packs.


## Plan of Work


### Milestone 1: a standalone distribution reaches Danwa

At the end of this milestone, a mention in a live Danwa server produces an authorized delivery
attempt from executables that contain no Kikan code.

Create `packs/danwa-distribution` with three executables: `shikigami-danwa-worker`,
`shikigami-danwa-consume-events` and `shikigami-danwa`, the combined command. All use one
pack list, `[standaloneDanwaPack]`. Copy the shape of the matching mains in
`packs/kikan-shikigami/app/`.

Add `DanwaPack.Authority` with the `danwa-grants` adapter, and export `standaloneDanwaPack`,
which is `danwaPack` plus that adapter. It allows `EmitOutput` for `danwa.conversation`, and
refuses every other action with a reason that names the mode.

Add a declaration, `packs/danwa-distribution/agents/greeter.dhall`, that uses the Danwa
pack's own Dhall helper and the built-in `noop-summary` task, so no model key is needed. Then
follow Concrete Steps against a real server and record Danwa's exact response. If Danwa
accepts the reply, correct the first finding above and still do Milestone 2, because the
author must be the agent that was addressed.


### Milestone 2: the reply has the right author

At the end of this milestone, the live thread shows the reply from the agent's participant.

Add an optional `author` to `DanwaConversationOutput`. When it is absent, the JSON is the
same as before, so stored outputs keep decoding. `danwaChannel` sets it to the inbound
message's `agentParticipantId`. A post with no `author` uses `sinks.danwa.agent_participant`,
which is also the participant that opens and joins a new thread. Stop sending the identity
text as an author.

When Danwa refuses a post that used the placeholder `part_shikigami`, make the recorded
failure say that `sinks.danwa.agent_participant` must be set.

Replace the stub in `danwa-pack:test-support` with one that applies Danwa's rules: 400 for an
author that is not a valid `part_` id, and 422 with `participant_not_active` for an author
that has not joined. The old stub accepted anything, which is how the wrong author went
unnoticed.


### Milestone 3: make it usable by someone else

At the end of this milestone, a person who has not read this plan can set it up.

Write `docs/user/danwa-agents.md`, from an empty database to a reply in a thread, and link it
from the user guide index. State that anyone who can mention an agent in Danwa can make it
run. State the limit on mentions: load one Danwa agent, and read a topic that carries
mentions of that agent only, because every loaded agent answers every mention it receives
and signs as the participant that was mentioned. Plan 178 removes the limit and rewrites that
part of the guide. State that this distribution is for one operator and must not be used with
`trust.tier=multi-tenant`, because `danwa-grants` does not separate tenants. Update
`docs/architecture/packages.md` and `docs/operations/configuration.md`. Write an ADR on the
`danwa-grants` authority with the next free number in `docs/adr/`.


## Concrete Steps

Run from the repository root inside `nix develop`:

```bash
cabal build all
cabal test danwa-pack danwa-distribution kafka-intake kikan-shikigami-test
just kernel-fitness
just api-baseline
```

M2 adds a field to the provisional surface `kikan-output-helpers`. Review it, then run
`just api-baseline-pin kikan-output-helpers`.

For the live run, confirm the shared broker. It is managed globally, so do not start another
on its port. Other consumers may read `danwa.message-addressed.v1` on it, and they would run
their own agents on this run's mentions. Create a topic for this run and set `TOPIC` in every
terminal:

```bash
rpk cluster info --brokers 127.0.0.1:9092
export TOPIC=shikigami-plan-180.message-addressed
rpk topic create "$TOPIC" --brokers 127.0.0.1:9092
```

Start Danwa from its own checkout (`mori path mori://shinzui/danwa`) in standalone mode. Follow
the Quick start in its `README.md` for a disposable database, then use two terminals:

```bash
DANWA_HTTP_PORT=8080 cabal run danwa-server
```

The `danwa-integration.dhall` checked into Danwa names the default topic, so write one for
this run outside the checkout:

```bash
printf '{ brokers = "127.0.0.1:9092", topic = "%s", batchSize = 100 }\n' "$TOPIC" \
  > "$TMPDIR/danwa-integration-plan-180.dhall"
export DANWA_INTEGRATION_EVENTS_ENABLED=true
export DANWA_INTEGRATION_CONFIG="$TMPDIR/danwa-integration-plan-180.dhall"
cabal run danwa-workers:danwa-worker -fkafka
```

If the worker refuses that file, set `DANWA_INTEGRATION_BROKERS` and
`DANWA_INTEGRATION_TOPIC` in its place, as Danwa's `docs/configuration.md` describes.

Back in Shikigami, set these in every terminal, using a disposable database that
`shikigami db` has migrated:

```bash
export PG_CONNECTION_STRING="postgresql://localhost/shikigami_danwa_demo"
export SHIKIGAMI_SINKS_DANWA_BASE_URL=http://localhost:8080
```

```bash
cabal run shikigami-danwa -- admin grants grant greeter danwa.conversation --by operator
cabal run shikigami-danwa-consume-events -- --agents packs/danwa-distribution/agents \
  --broker 127.0.0.1:9092 --topic "$TOPIC" --group shikigami-danwa-demo
```

```bash
cabal run shikigami-danwa-worker -- --agents packs/danwa-distribution/agents \
  --set authorization.actions.mode=danwa-grants
```

Post a message as a person and mention the agent:

```bash
D=http://localhost:8080
ME=part_01h455vb4pex5vsknk084sn02s
AGENT=part_01h455vb4pex5vsknk084sn02q
J='Content-Type: application/json'
C=$(curl -s $D/conversations -H "$J" -d "{\"startedBy\":\"$ME\",\"kind\":\"thread\"}" | jq -r .conversationId)
curl -s $D/conversations/$C/participants -H "$J" -d "{\"participantId\":\"$ME\",\"participantType\":\"human\"}"
curl -s $D/conversations/$C/participants -H "$J" -d "{\"participantId\":\"$AGENT\",\"participantType\":\"agent\"}"
M=$(curl -s $D/conversations/$C/messages -H "$J" -d "{\"author\":\"$ME\",\"content\":\"Hello\"}" | jq -r .messageId)
curl -s $D/conversations/$C/messages/$M/embellishments -H "$J" \
  -d "{\"kind\":\"mention\",\"addedBy\":\"$ME\",\"payload\":{\"agentParticipantId\":\"$AGENT\"}}"
curl -s $D/conversations/$C/messages | jq '.. | objects | select(has("author")) | {author, content}'
```

After M2 the last command prints the person's message and one from the agent:

```text
{ "author": "part_01h455vb4pex5vsknk084sn02s", "content": "Hello" }
{ "author": "part_01h455vb4pex5vsknk084sn02q", "content": "…" }
```


## Validation and Acceptance

M1 is accepted when the live mention leads to an approved decision by `danwa-grants` in the
action record and a delivery attempt whose response is written in this plan. Tests show that
the authority refuses other output kinds, capabilities and coding-agent launches; that an
agent with no output grant posts nothing; and that the worker refuses to start with
`authorization.actions.mode=kikan`. The boundary test covers the new distribution's
dependencies and finds no Kikan package.

M2 is accepted when the live run ends with exactly one reply, authored by the mentioned
participant. A run started directly opens a new thread when `sinks.danwa.agent_participant`
is a valid id, and fails with a message naming that key when it is the placeholder. An output
stored without `author` still decodes. The new stub makes the old behavior fail. The Kikan
distribution's output tests pass with the same author rule.

The same run measures the path. The example agent calls no model, so the time from adding
the mention to the reply's `postedAt` is the cost of the transport alone: Danwa's worker and
publisher, the broker, Shikigami's consumer, run queue and outbox publisher. Three of those
poll once a second, so expect two to four seconds. Write the number in the transcript. If it
is more than ten, find the slow part before accepting the milestone, because every hop
between two agents in plan 178 pays the same cost.

M3 is accepted when following `docs/user/danwa-agents.md` alone, from an empty database,
reaches a reply. Save that transcript in `docs/evidence/plan-180/`. `just user-docs-validate`
passes.

Known limit: a reply is sent without a de-duplication key, as today, so a crash between
Danwa's acceptance and Shikigami's receipt can post it twice.
[Plan 178](178-let-agents-hold-bounded-peer-conversations-through-danwa.md) adds the key for
replies that address a peer.


## Idempotence and Recovery

There is no migration and no workflow step change. Repeated mentions of the same agent on the
same message produce one event. Use disposable databases, a topic and a consumer group name
of your own, and remove them afterwards; delete the topic with
`rpk topic delete "$TOPIC" --brokers 127.0.0.1:9092`. Stop only the processes you started, by
their saved process ids. Reverting M2 restores the old author; outputs already stored with `author` still decode,
because the older decoder ignores unknown fields. Confirm that with a test before relying on it.


## Interfaces and Dependencies

Requires plan 179 complete. No new library is needed.

In `packs/danwa-pack`:

```haskell
module DanwaPack.Authority (danwaGrantsAuthority) where
danwaGrantsAuthority :: AuthorityAdapter   -- mode "danwa-grants", DecidedByOperator

module DanwaPack (danwaPack, standaloneDanwaPack, danwaPackName) where
standaloneDanwaPack :: FlowPack            -- danwaPack with danwaGrantsAuthority

data DanwaConversationOutput = DanwaConversationOutput
  { topic :: !Text,
    thread :: !(Maybe DanwaTarget),
    author :: !(Maybe (DeclarationCoordinate "danwa-participant"))
  }
```

`packs/danwa-distribution` depends on `danwa-pack`, `kafka-intake:consumer`,
`shikigami-workers`, `shikigami-agent` and `shikigami-server`. Only the consumer executable
links Kafka.

Commits follow Conventional Commits and end with:

```text
MasterPlan: docs/masterplans/32-let-agents-hold-peer-conversations-through-danwa-without-kikan.md
ExecPlan: docs/plans/180-run-a-danwa-agent-without-kikan.md
Intention: intention_01mb3y4ymheeva8fwnq3r6k1fc
```


Revision, 2026-12-30: reviewed against Shikigami and Danwa's source before implementation.
The plan now states which mentions a deployment answers until plan 178 ties agents to
participants, runs its live check on a topic of its own, measures the transport, and gives
the stub Danwa's two refusals.
