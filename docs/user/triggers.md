---
type: "Reference"
title: "Triggers — when an agent fires"
description: "Look up manual, schedule, stream, and addressed-event triggers and their feedback guards."
docId: "DOC-4"
tags: ["triggers", "scheduling", "events"]
generated:
  by: process:shikigami-user-docs-okf-migration
  at: 2026-12-19T12:00:00Z
---

# Triggers — *when* an agent fires

An agent defaults to `Manual`. Select one of the other three trigger classes
when a scheduler or an intake adapter should start runs automatically.

```dhall
let Trigger =
      < Schedule : { cron : Text }
      | Stream   : { match : StreamMatch }
      | Event    : { eventType : Text }
      | Manual
      >
```

| Class | Constructor | Fires when… | Reaches the agent via… |
| --- | --- | --- | --- |
| **Manual** | `Trigger.Manual` | an operator requests a run | `shikigami local run` or explicit admission |
| **Schedule** | `Trigger.Schedule` | the clock matches a cron expression | a due-time job on the worker queue |
| **Stream** | `Trigger.Stream` | a matching `activity.v1` envelope is published | the Kafka stream consumer |
| **Event** | `Trigger.Event` | a public integration event or direct command addresses the agent | the integration-event consumer or run queue |

## Manual — on demand

Omit `trigger` or write `trigger = A.Trigger.Manual`. Schedulers and consumers
skip a manual declaration. For a local cron agent, use `trigger = R.every "0 7 * * *"`
for a daily run and start `shikigami local up` after granting access to
the repository. See [routine agents](routine-agents.md).

## Schedule — the clock

```dhall
trigger = A.Trigger.Schedule { cron = "* * * * *" }   -- every minute
```

A standard five-field cron expression. `shikigami-scheduler` arms schedule timers;
timer firing enqueues a due-time job that `shikigami-worker` executes. Use this for recurring work — a digest every morning, a heartbeat every
minute, a weekly rollup.

The [active-work watchdog](watchdog.md) uses this schedule path with its own
verified principal and operator-funded allowance for each admitted tick. Configure
the same watchdog settings in scheduler and worker; the declaration alone grants
no spend. Recurring objective supervision requires a separate [mandate](../operations/recurring-objectives.md).

## Stream — observe `activity.v1`

```dhall
trigger =
  A.Trigger.Stream
    { match =
        { verb        = Some "ticket.received"   -- match this verb (optional)
        , source      = None Text                -- match this source (optional)
        , subjectType = Some "ticket"            -- match this subject type (optional)
        , verbs       = [] : List Text           -- OR match any verb in this list (empty = any)
        }
    }
```

The Stream trigger binds the **one** `activity.v1` topic — the unified river of everything
that happens in the system — and fires the agent for each envelope that matches its
predicate. It never binds raw per-service topics.

### How matching works

`StreamMatch` is an **AND of the predicates that are present**:

- `verb`, `source`, `subjectType` — each `Optional Text`. A `Some "x"` predicate must equal
  the envelope's field; a `None Text` predicate is ignored.
- `verbs` — a `List Text` for matching **any** of several verbs (the multi-verb case). An
  empty list matches any verb. This is how a detector watches both
  `["intention.declared", "action.recorded"]` on one subject.

An envelope matches when **all present predicates** hold. Examples:

| `match` | Fires on |
| --- | --- |
| `{ verb = Some "x", subjectType = None, source = None, verbs = [] }` | every `x` activity, any subject |
| `{ subjectType = Some "ticket", verb = None, source = None, verbs = [] }` | every activity about a `ticket` |
| `{ verbs = ["a","b"], subjectType = Some "intention", … }` | `a` or `b` activities about an `intention` |

### The feedback guard

By default the stream consumer **excludes activities produced by agents**
(`actor.kind = "agent"`). This prevents feedback loops: an agent's own digest reappearing on
the stream does not re-trigger detectors that watch human activity.

To intentionally match agent-produced activities (a "meta-detector" that watches other
agents), pass `--include-agent-actors` to the stream consumer:

```bash
$ cabal run kikan-shikigami-consume-stream -- --agents agents --include-agent-actors
```

See **[The Living Loop](./living-loop.md)** for how a digest *does* legitimately trigger a
second agent.

A stream agent can also observe rather than act on every match: see
[Unrequested work](unrequested-work.md) for an agent that reads a channel under a budget and
proposes what it notices.

## Event — addressed delivery

```dhall
trigger = A.Trigger.Event { eventType = "ticket.escalated" }
```

An Event-triggered agent runs when it is **addressed directly**. This is the path for public
integration events and commands that already know their recipient. Event triggers bypass
`activity.v1`; they match the integration event's `eventType` or are enqueued directly as a
run job.

Consume a public integration-event topic with `consume-events`:

```bash
$ cabal run kikan-shikigami-consume-events -- \
    --agents agents \
    --broker 127.0.0.1:9092 \
    --topic danwa.message-addressed.v1
```

For Danwa conversations, declare:

```dhall
trigger = A.Trigger.Event { eventType = "danwa.message-addressed-to-agent" }
```

Danwa publishes that public event type to `danwa.message-addressed.v1` when integration
events are enabled. Shikigami consumes the topic and uses Danwa's HTTP API for replies. It
must not read Danwa's database, private event store, read models, or outbox tables.

Every agent that declares this event answers every mention it receives, until you list the
agents' participants in `sinks.danwa.peers`. Then only the mentioned agent runs, and agents can
address each other: see [Agents in Danwa threads](danwa-agents.md#let-agents-ask-each-other).

Enqueue an addressed run by hand with `enqueue-run`:

```bash
$ shikigami admin runs enqueue my-agent --payload '{"ticketId":"T-42"}'
```

The worker drains the queue and runs the named agent with that payload. Manual enqueueing is
useful for local smoke tests and command-style integrations that do not use a broker.

Remote callers can use `POST /agents/{agentName}/runs` or `shikigami api runs
request` with an agent-scoped idempotency key. This path addresses any enabled,
lifecycle-admitted declaration directly, regardless of its normal trigger. It
atomically records acceptance and queues the job; the worker executes later.
See the [HTTP API guide](http-api.md) for authentication and status polling.

## Choosing a trigger

| If the agent should run… | Use |
| --- | --- |
| on a fixed cadence | `Schedule` |
| whenever something happens in the system | `Stream` |
| when a person requests it | `Manual` |
| when a matching public integration event addresses it | `Event` |
