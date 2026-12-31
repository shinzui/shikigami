# Two agents talk through Danwa and stop

Runs of 2026-12-30 (times below are UTC, on 2026-12-31) for
[plan 178](../../plans/178-let-agents-hold-bounded-peer-conversations-through-danwa.md), against
Danwa at `b71cc776fece82883366e02de4c3bdf01630d024`, a local Kafka broker, a topic made for the
runs and disposable databases. The agents are
[`planner` and `researcher`](../../../packs/danwa-distribution/agents/peers), with a wake limit
of 6.

**No real model was used.** The only provider key on this machine, `OPENAI_API_KEY`, is refused
by OpenAI with 401. A scripted model on localhost answered at once, by fixed rules. The runs
therefore say nothing about when a model chooses to hand over, or how good an answer is.
Everything else is the shipped code.

In the tables, `…02q` is `planner`, `…02r` is `researcher` and `…02s` is the person.

## An exchange that ends by itself

At `b32bbe8a`, one mention of `planner`:

| Posted | Author | Message | Woke |
| --- | --- | --- | --- |
| 03:31:13.196 | `…02s` | asks which GHC is supported | `planner`, by a mention |
| 03:31:20.058 | `…02q` | `@researcher` which GHC is supported? | `researcher` |
| 03:31:27.076 | `…02r` | `@planner` gives the version | `planner` |
| 03:31:34.100 | `…02q` | final answer | nobody |

## An exchange that would never end

At `5b2c9b46`, both agents always hand over to each other. The thread held 8 messages: the
person's and 7 replies. The last reply addressed `researcher` and woke nobody.

```text
$ shikigami-danwa admin conversations show conv_01mb532772etdbh23w48m39waa
conversation  conv_01mb532772etdbh23w48m39waa

lanes (shikigami.conversation)
  planner  epoch 0  conversation~conv_01mb532772etdbh23w48m39waa
  researcher  epoch 0  conversation-agent~conv_01mb532772etdbh23w48m39waa~researcher~e0

round         1, opened by msg_01mb53278peex8j5h89ve57nbt at 2026-12-31T03:42:26.086228Z
wakes used    6

replies, latest first
  2026-12-31T03:43:16.184799Z  round 1  planner  limit_reached  researcher  answering msg_01mb533hm6ec2b05m1tpqwev9t
  2026-12-31T03:43:09.055334Z  round 1  researcher  granted  planner  answering msg_01mb533araek4sbs33p1936tbt
  2026-12-31T03:43:01.969144Z  round 1  planner  granted  researcher  answering msg_01mb5333wpe059ndn9ntfc1pqt
  2026-12-31T03:42:54.848916Z  round 1  researcher  granted  planner  answering msg_01mb532x18efsbrq3kwedhwksk
  2026-12-31T03:42:47.74325Z  round 1  planner  granted  researcher  answering msg_01mb532p5hegysfw8ab8geq9w6
  2026-12-31T03:42:40.601095Z  round 1  researcher  granted  planner  answering msg_01mb532f9ce849621h78vvk07n
  2026-12-31T03:42:33.456511Z  round 1  planner  granted  researcher  answering msg_01mb53278peex8j5h89ve57nbt
```

## An agent opens a thread

One run of `planner`, started with `admin enqueue-run` and no message from anyone:

| Posted | Author | Message | Woke |
| --- | --- | --- | --- |
| 03:43:58.272 | `…02q` | `[release-planning]`, then `@researcher` which GHC is supported? | `researcher` |
| 03:44:05.320 | `…02r` | `@planner` gives the version | `planner` |
| 03:44:13.363 | `…02q` | final answer | nobody |

`conversations show` printed round 1, `opened by an agent`, with 1 wake used. The opening
message is not counted.

The first attempt failed. The example agents' topic was `release planning`, and a topic with a
space is refused when an agent opens a thread
([FRIC-172](../../friction-log/172-a-danwa-topic-with-a-space-loads-and-validates-and-is-refused-only-when-the-agent-opens-a-thread.md)).
The topic is now `release-planning`.

## How long a hop takes

From one reply's decision to the next, over the six hops above: 7.09 to 7.15 seconds. The
scripted model takes no noticeable time, so this is what Shikigami, Danwa and the broker add to
a model call. One hop of an earlier run, from its journal:

| Part | Seconds |
| --- | --- |
| The decision is stored, and Danwa accepts the reply | 0.7 |
| The mention reaches the other agent's run queue and its turn starts | 1.0 |
| The skill's execution, one phase for each one-second resume pass | 4.5 |
| The conversation resumes and stores the reply | 1.0 |

The plan expected 2 to 4 seconds. The path between the agents takes 2; the rest is the durable
execution every skill turn uses
([FRIC-173](../../friction-log/173-a-skill-turn-spends-five-one-second-resume-passes-besides-its-model-call.md)).
It is under the 10 seconds at which the plan asks for a fix.

## Not run

- An exchange with a real model.
- The same declarations and setting in the Kikan distribution under Kikan-En's authority. The
  Kikan worker accepts the setting: its `--check-config` passes with it.
