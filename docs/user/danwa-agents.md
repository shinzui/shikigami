---
type: "Tutorial"
title: "Agents in Danwa threads"
description: "Run an agent that answers when someone mentions it in a Danwa thread, without the Kikan services."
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
- **Load one agent, and read a topic that carries mentions of that agent only.** Every loaded
  agent that listens for mentions answers every mention it receives, and signs as whichever
  participant was mentioned.
- **This setup is for one operator.** Keep the default `trust.tier`, `contained`. Do not use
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
behavior that calls a model needs its
[provider key](../operations/configuration.md).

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
| A refusal for a missing grant | Grant the agent `danwa.conversation`, as in step 3. |

A message can be posted twice if the worker stops between Danwa accepting it and Shikigami
recording that.
