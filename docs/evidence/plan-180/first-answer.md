# An agent answers in Danwa without Kikan

Runs of 2026-12-30 for [plan 180](../../plans/180-run-a-danwa-agent-without-kikan.md), against
Danwa at `b71cc776fece82883366e02de4c3bdf01630d024`, a local Kafka broker and disposable
databases. Danwa listened on port 8097, because 8080 was in use, and published to a topic made
for the run. No model was called.

## Before: Danwa refuses the old reply

At `4da3956c`, with the client pinned at `301bc1b`, a mention ran the agent and the authority
allowed the post. The author was the agent's Shikigami identity. Danwa refused it:

```text
authority.decided  allowed  danwa.conversation:conv_01mb4wy79hef9905z3z0m59ztt  reference=danwa-grants
sink_deliveries    dead     permanent HTTP failure: unexpected status 400
{"code":"invalid_request_body","detail":"Invalid JSON request body","retryable":false,"status":400,…}
```

## After: the mentioned participant answers

At `85ea9051`, five threads were opened within half a second, each with one mention:

| Mention added | Reply `postedAt` | Seconds | Replies |
| --- | --- | --- | --- |
| 02:09:53.589 | 02:09:57.448 | 3.86 | 1 |
| 02:09:53.717 | 02:09:57.453 | 3.74 | 1 |
| 02:09:53.843 | 02:09:57.456 | 3.61 | 1 |
| 02:09:53.966 | 02:09:57.460 | 3.49 | 1 |
| 02:09:54.094 | 02:09:57.464 | 3.37 | 1 |

Every reply's author was `part_01h455vb4pex5vsknk084sn02q`, the mentioned participant, while
`sinks.danwa.agent_participant` still held its placeholder.

## A run started by hand

`shikigami-danwa admin enqueue-run greeter`, first with the placeholder and then with a valid
participant:

```text
dead                  sinks.danwa.agent_participant is not a Danwa id: malformed TypeID text: Invalid UUID part!
conversation-started  conv_01mb4y045yev1v672w5rpapb78
delivered             msg_01mb4y0474ehqt22eccnnm75st

{"author":"part_01h455vb4pex5vsknk084sn02q","content":"[greetings]\nnoop-summary produced a fixed digest"}
```

## The guide, from an empty database

The command blocks of [the guide](../../user/danwa-agents.md) were extracted and run in order.
Only the port, topic and consumer group were replaced, and each `cabal run` of a Shikigami
command by the program it runs. Danwa was started from programs built beforehand. The first
attempt stopped at the migration step, which named the wrong variable; the guide was corrected
and run again from an empty database:

```text
granted greeter danwa.conversation
{"author":"part_01h455vb4pex5vsknk084sn02s","content":"Hello"}
{"author":"part_01h455vb4pex5vsknk084sn02q","content":"noop-summary produced a fixed digest"}

 greeter │ delivered            │ msg_01mb4y456kebtsxp2m4vpre7ze     (the run started by hand)
 greeter │ conversation-started │ conv_01mb4y455menyr471psrhrghpy
 greeter │ delivered            │ msg_01mb4y3ya2eqfajs6h8atcxz57     (the answer to the mention)
```
