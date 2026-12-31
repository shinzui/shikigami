# Agents answer in Danwa on the operator's own login

Runs of 2026-12-30 (times below are UTC, on 2026-12-31) for
[plan 183](../../plans/183-run-queued-agents-on-the-operator-s-claude-code-or-codex-login.md), at
`d1ee7658`, against Danwa at `65da493` with its programs built from
`b71cc776fece82883366e02de4c3bdf01630d024`, a local Kafka broker, a topic made for the runs and
disposable databases. The agents are
[`planner` and `researcher`](../../../packs/danwa-distribution/agents/peers).

`shikigami-danwa-worker` ran with `trust.tier=local-operator` and
`behavior.provider=claude-code`, then `codex`. `OPENAI_API_KEY` and `ANTHROPIC_API_KEY` were
unset, and no helper process stood between the worker and the command line. `worker.capacity` was
2. The limits were the defaults: 270 seconds for a turn, 135 for a silent session, 8 sessions.

In the tables, `…02q` is `planner`, `…02r` is `researcher` and `…02s` is the person.

## Claude Code 2.1.358 with `claude-sonnet-5-6`

A person asked `planner` for a plan that depends on a GHC version nobody had stated.

| Posted | Author | Message |
| --- | --- | --- |
| 05:02:33 | `…02s` | asks for the plan |
| 05:02:46 | `…02q` | asks `@researcher` for the version |
| 05:05:15 | `…02r` | tells `@planner` a version from memory, and where to check it |
| 05:11:50 | `…02q` | the plan, with that check as its first step; addresses nobody |

Two things made it slow. Both are what the plan set out to handle.

**A session hung and was replaced.** `researcher`'s first session sent nothing. The worker ended
it after 135 seconds and started another, which answered in 6. The turn did not fail:

```text
05:02:49 started    se19809b1
05:05:04 ended      se19809b1  silent, 135 s
05:05:04 restarted  sf1c0b149  the session was silent
05:05:11 ended      sf1c0b149  finished, 6 s
```

**The worker was stopped during a turn.** `planner`'s second session had sent nothing for 51
seconds when the worker got SIGTERM at 05:06:09. The worker gave the turn 30 seconds to finish,
then ended the session at 05:06:39 with the reason `released`, and exited. No `claude` process
was left. A new worker had started at 05:06:31. It answered the turn at 05:11:41, 6 minutes and
23 seconds after the interrupted attempt began: 330 seconds for that attempt's lease, and 53 more
until the turn ran.

While the first session hung, a person mentioned each agent in a thread of its own at the same
moment. Both were answered, in 11 and 15 seconds. One slot of two was free, so their model calls
ran one after the other.

## Codex 0.180.0 with its default model

The same question, in a new thread. Three sessions finished in 4, 10 and 6 seconds.

| Posted | Author | Message |
| --- | --- | --- |
| 05:12:14 | `…02s` | asks for the plan |
| 05:12:27 | `…02q` | asks `@researcher` for the version |
| 05:12:46 | `…02r` | tells `@planner` it cannot confirm one, and what to check |
| 05:13:00 | `…02q` | the plan; addresses nobody |

## How the sessions ended

| Command line | `finished` | `silent` | `released` |
| --- | --- | --- | --- |
| Claude Code | 5, in 3 to 6 seconds each | 1 | 1 |
| Codex | 3, in 4 to 10 seconds each | 0 | 0 |

A worker with no work stopped 1 second after SIGTERM. Why Claude Code hangs is not known. The
hung process had used 0.35 seconds of processor time and held open connections.

## Not shown here

These agents use no tools, so no real session waited for a tool result, was displaced or was
idle. The fake command line in
[`CliSessionSpec`](../../../shikigami-core/test/Shikigami/CliSessionSpec.hs) covers those.
