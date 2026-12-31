---
type: "Tutorial"
title: "Agents in Danwa threads"
description: "Run agents that answer when someone mentions them in a Danwa thread, and let them ask each other, without the Kikan services."
docId: "DOC-27"
tags: ["danwa", "conversations", "distributions"]
generated:
  by: process:claude-code
  at: "2026-12-30T00:00:00Z"
---

# Agents in Danwa threads

Danwa holds conversations. When someone mentions an agent in a thread, Shikigami can run that
agent and post its answer under the message. This guide takes you from an empty database to
that first answer. You need Danwa, a Kafka broker and PostgreSQL; you do not need any Kikan
service or a model key.

## Before you start

- **Anyone who can mention the agent can make it run.** Danwa's participants are the only
  gate. Load an agent whose work you would let any of them start.
- **With one agent, read a topic that carries mentions of that agent only.** Without
  `sinks.danwa.peers`, every loaded agent that listens for mentions answers every mention it
  receives, and signs as whichever participant was mentioned. To run more than one, see
  [Let agents ask each other](#let-agents-ask-each-other).
- **This setup is for one operator.** Keep the default `trust.tier`, `contained`, unless you
  [use your own Claude Code or Codex login](#use-your-own-agent). Do not use
  `multi-tenant`: the authority below does not separate tenants, and nothing refuses the
  combination.
- **The agent can post to Danwa and do nothing else that needs a decision.** Tools,
  capabilities, coding agents and every other output are refused.
- There is no scheduler here, so an agent with a `Schedule` trigger does not run.

The commands come from `packs/danwa-distribution`: `shikigami-danwa-worker` runs agents,
`shikigami-danwa-consume-events` reads mentions from Kafka, and `shikigami-danwa` is the
`shikigami` command with Danwa composed in.

## 1. Build and create a database

From the Shikigami checkout, inside `nix develop`, with PostgreSQL running
([setup](getting-started.md#set-up-the-database-for-sessions-queues-and-consumers)):

```bash
cabal build danwa-distribution exe:shikigami-migrate
createdb shikigami_danwa
export PG_CONNECTION_STRING="host=$PGHOST dbname=shikigami_danwa user=$(id -un)"
DATABASE_URL="$PG_CONNECTION_STRING" cabal run shikigami-migrate -- up
```

Set these in every Shikigami terminal, beside `PG_CONNECTION_STRING`:

```bash
export TOPIC=danwa.message-addressed.v1
export SHIKIGAMI_AGENTS_DIRECTORY=packs/danwa-distribution/agents
export SHIKIGAMI_SINKS_DANWA_BASE_URL=http://localhost:8080
export SHIKIGAMI_SINKS_DANWA_AGENT_PARTICIPANT=part_01h455vb4pex5vsknk084sn02q
```

The agents directory holds one agent, `greeter`. It calls no model and always gives the same
answer. The participant is who the agent speaks as when nobody mentioned it, such as a run you
start by hand. It must be a Danwa participant id; the default is a placeholder that Shikigami
refuses when it sends a message.

## 2. Start Danwa

Create Danwa's database and start its worker and server as its README describes
([Danwa](mori://shinzui/danwa)). In the worker's terminal, turn on the public events first:

```bash
export DANWA_INTEGRATION_EVENTS_ENABLED=true
export DANWA_INTEGRATION_BROKERS=127.0.0.1:9092
export DANWA_INTEGRATION_TOPIC=danwa.message-addressed.v1
cabal run danwa-worker
```

Start the worker before the server. Without it, the server answers `503 projection_timeout`.

## 3. Let the agent post, and start it

Two things allow a post. The grant names the agent that may use the output:

```bash
cabal run shikigami-danwa -- admin grants grant greeter danwa.conversation --by operator
```

The authority decides each post. `danwa-grants` allows Danwa posts and refuses everything
else. With no authority configured, every post is refused.

Start the worker:

```bash
cabal run shikigami-danwa-worker -- --set authorization.actions.mode=danwa-grants
```

Start the consumer in another terminal:

```bash
cabal run shikigami-danwa-consume-events -- --broker 127.0.0.1:9092 --topic "$TOPIC" --group shikigami-danwa
```

## 4. Mention the agent

Open a thread with you and the agent in it, say something, and mention the agent on that
message. In Danwa's standalone mode a participant id is any id you choose with the right form.

```bash
D=$SHIKIGAMI_SINKS_DANWA_BASE_URL
ME=part_01h455vb4pex5vsknk084sn02s
AGENT=part_01h455vb4pex5vsknk084sn02q
post() { curl -s "$D/$1" -H 'Content-Type: application/json' -d "$2"; }

C=$(post conversations "{\"startedBy\":\"$ME\",\"kind\":\"thread\"}" | jq -r .conversationId)
post "conversations/$C/participants" "{\"participantId\":\"$ME\",\"participantType\":\"human\"}"
post "conversations/$C/participants" "{\"participantId\":\"$AGENT\",\"participantType\":\"agent\"}"
M=$(post "conversations/$C/messages" "{\"author\":\"$ME\",\"content\":\"Hello\"}" | jq -r .messageId)
post "conversations/$C/messages/$M/embellishments" \
  "{\"kind\":\"mention\",\"addedBy\":\"$ME\",\"payload\":{\"agentParticipantId\":\"$AGENT\"}}"
```

The answer arrives in two to four seconds:

```bash
curl -s "$D/conversations/$C/messages" | jq -c '.. | objects | select(has("author")) | {author, content}'
```

```text
{"author":"part_01h455vb4pex5vsknk084sn02s","content":"Hello"}
{"author":"part_01h455vb4pex5vsknk084sn02q","content":"noop-summary produced a fixed digest"}
```

A run started by hand opens a thread of its own, on the topic the declaration names:

```bash
cabal run shikigami-danwa -- admin enqueue-run greeter
```

## Use your own agent

Copy [`greeter.dhall`](../../packs/danwa-distribution/agents/greeter.dhall) into your own
directory, change its name and its [behavior](behaviors.md), and point
`SHIKIGAMI_AGENTS_DIRECTORY` at that directory. Grant the new name `danwa.conversation`. A
behavior that calls a model needs one of these:

- **Your Claude Code or Codex login**, on your own machine and with no key. Start the worker with
  `trust.tier=local-operator` and `behavior.provider=claude-code` or `codex`:

  ```bash
  cabal build exe:shikigami-local
  export SHIKIGAMI_LOCAL=$(cabal list-bin exe:shikigami-local)
  cabal run shikigami-danwa-worker -- --set authorization.actions.mode=danwa-grants \
    --set trust.tier=local-operator --set behavior.provider=claude-code
  ```

  Everyone who can mention the agent then spends your login's usage. Read
  [A worker on your login](local-operator.md#a-worker-on-your-login) first.
- **A [provider key](../operations/configuration.md#choosing-a-model-provider)** for Anthropic or
  OpenAI, under any tier.

## Let agents ask each other

An agent can ask another by starting a line of its reply with `@` and the other's name. The
other agent answers in the same thread, and people can read it and join in. You decide which
agents may do this and how often.

Name each agent's Danwa participant and whom it may address, in both the worker's and the
consumer's environment:

```bash
export SHIKIGAMI_AGENTS_DIRECTORY=packs/danwa-distribution/agents/peers
export SHIKIGAMI_SINKS_DANWA_PEERS='{
  "wakeLimit": 6,
  "agents": {
    "planner":    { "participant": "part_01h455vb4pex5vsknk084sn02q", "mayAddress": ["researcher"] },
    "researcher": { "participant": "part_01h455vb4pex5vsknk084sn02r", "mayAddress": ["planner"] }
  }
}'
```

Grant each agent `danwa.conversation` as in step 3, and give the worker a
[model](#use-your-own-agent), because these two agents call one. Then mention
`planner` in a thread, as in step 4.

The worker makes one model call at a time. To let agents in different threads answer at once, set
`SHIKIGAMI_WORKER_CAPACITY='{"execution":2,"advances":2}'`.

What changes when this setting is present:

- Only the agent whose participant was mentioned runs, and each agent speaks as its own
  participant. Each has its own memory of the thread.
- An agent is shown who wrote to it, whom it may address, and the thread's latest 20 messages,
  each cut to 2,000 characters.
- `wakeLimit` is how many times agents may wake each other after one message from a person. It
  is from 1 to 100, and 6 if you leave it out. When it is used up, the next reply is posted and
  wakes nobody. Your next mention starts again.
- An agent that starts a thread itself can wake the agents it may address. That message is not
  counted; their replies are.

Anyone this setting does not list counts as a person, so list every agent that posts in these
threads, including agents that run elsewhere.

`@name` counts only at the start of a line and outside code blocks. A name that is not in
`mayAddress` stays plain text.

### See why an exchange stopped

```bash
cabal run shikigami-danwa -- admin conversations show "$C"
```

```text
conversation  conv_01mb529qj5eq8r3sn1hbg91q10

lanes (shikigami.conversation)
  planner  epoch 0  conversation~conv_01mb529qj5eq8r3sn1hbg91q10
  researcher  epoch 0  conversation-agent~conv_01mb529qj5eq8r3sn1hbg91q10~researcher~e0

round         1, opened by msg_01mb529qm1ec0s7904jhem5zpv at 2026-12-31T03:29:03.637078Z
wakes used    6

replies, latest first
  2026-12-31T03:29:53.884625Z  round 1  planner  limit_reached  researcher  answering msg_01mb52b1vvefqaspw7s7hcvn9e
  …
```

`granted` woke the agents it names. `limit_reached` did not, because the round had too few
wakes left. `none` asked for nobody. The command prints ids and names and no message text. Add
`--json` for a script. The worker logs the same decisions as `conversation.peers_addressed`,
`conversation.peer_limit_reached` and `conversation.address_not_permitted`.

### Stop an exchange

Stop the worker to stop everything at once. To stop one agent in one thread, remove its
participant from the Danwa conversation: Danwa then drops mentions of it. Removing the setting
returns to the behavior without peers.

## When no answer arrives

Read the worker's log and the delivery's reason:

```bash
psql "$PG_CONNECTION_STRING" -c 'select agent, status, detail from shikigami.sink_deliveries order by updated_at desc limit 5'
```

| What you see | What to do |
| --- | --- |
| No row, and the consumer logged nothing | Check that Danwa's worker publishes to the topic the consumer reads. |
| `sinks.danwa.agent_participant is not a Danwa id` | Set it to a participant id, as in step 1. |
| `danwa answered 422 participant_not_active` | The author has not joined the thread. Join it, then mention it again. |
| A refusal that names `authorization.actions.mode` | Start the worker with `danwa-grants`; the agent asked for something it does not allow, or no authority is set. |
| An answer takes minutes, and the worker logs `behavior.cli_session.ended` with `silent` | Claude Code or Codex hung and was started again. Lower `behavior.options.timeout_ms` to retry sooner. |
| Two agents are loaded and nothing runs | The mentioned participant is not one that `sinks.danwa.peers` lists. The consumer and the worker need the same setting. |
| A refusal for a missing grant | Grant the agent `danwa.conversation`, as in step 3. |

A message that wakes nobody can be posted twice if the worker stops between Danwa accepting it
and Shikigami recording that. One that wakes another agent is posted once.
