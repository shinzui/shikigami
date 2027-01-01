# What an operator can tell about a conversation that went quiet

Runs of 2027-01-01 (times are UTC), before any work on
[plan 182](../../plans/182-tell-the-thread-and-the-operator-when-a-conversation-turn-fails.md). They tested
whether `shikigami admin conversations show` explains why a peer conversation stopped, before
`mori://shinzui/shikigami-ui` builds a screen on the same facts.

Shikigami's programs were built at `d1ee7658`. Danwa's were built from a checkout newer than the pinned
`b71cc776fece82883366e02de4c3bdf01630d024`, and its exact revision was not recorded. Four deployments
ran at once, each with its own database, consumer group and participants, on one Kafka topic made for
the runs. The agents were [`planner` and `researcher`](../../../packs/danwa-distribution/agents/peers),
answering as `claude-sonnet-5-6` on a Claude Code login. The broken model was `behavior.provider=anthropic`
with an endpoint that refuses connections. Each case ran once.

## The cases and their records

A person asked `planner` for a plan that depends on a fact only `researcher` may give.

| Case | What happened | Lanes | Decisions, latest first | Wakes used |
| --- | --- | --- | --- | --- |
| Finished | The exchange ended by itself | both | `none`, `granted`, `granted` | 2 |
| In progress | `researcher` was still to answer | `planner` | `granted` | 1 |
| Limit | `wakeLimit` was 1 | both | `limit_reached`, `granted` | 1 |
| Refused name | `planner` wrote `@researcher` with an empty `mayAddress` | `planner` | `none` | 0 |
| Worker stopped | The worker stopped after the wake was granted | `planner` | `granted` | 1 |
| Peer failed | `researcher`'s model call failed | both | `granted` | 1 |
| First turn failed | `planner`'s model call failed | `planner` | none, and no round | none |
| After repair | The model worked again and the person asked again in that thread | `planner` | none, and no round | none |

- "In progress" and "worker stopped" gave the same record, apart from ids and times.
- "First turn failed" and "after repair" gave identical records. They hold no time at all, so nothing
  shows how long the thread has been quiet.
- The refused name appeared only in the worker's log, as `conversation.address_not_permitted`.

## A failed turn ends the thread for that agent

With the broken model, the worker logged `worker.conversation.accepted` for both turns and nothing
after it. Both conversation workflows were `completed`. The worker was then restarted with a working
model and the person wrote again in the same thread. The new message was refused with the old reason:

```text
20:29:31.767Z worker.conversation.dead_lettered agent=planner error=ExecutionOutputInvalid reason=permanent_conversation_failure
```

Plan 182 had found this by reading the code. The thread received no answer.

## Read without knowing the causes

A separate `claude-opus-5-6` agent received the eight records in mixed order, without conversation ids,
with the field meanings from [the guide](../../user/danwa-agents.md#see-why-an-exchange-stopped). It
was asked why each thread was quiet. It explained four of eight.

| Case | Answer | Right |
| --- | --- | --- |
| Finished | Finished normally, certain | yes |
| Limit | The limit stopped it, certain | yes |
| In progress | The peer is still starting, likely | yes |
| Peer failed | Failed or stuck, likely | yes, without telling which |
| First turn failed | Still working, a guess | no |
| After repair | Still working, a guess | no |
| Worker stopped | Nothing wrong yet, likely | no |
| Refused name | Ended normally, certain | no |

Seven records carried the time they were captured, seconds after the event. "Peer failed" was shown as
about five minutes old, after a check that its record had not changed. An older "worker stopped" record
would look more suspicious.

## Not shown here

- A human operator reading the records.
- A provider that answers with an error, or a model call that hangs.
- A lane whose epoch has ended.
