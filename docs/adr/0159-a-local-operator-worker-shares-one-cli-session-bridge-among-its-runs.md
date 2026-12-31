# 0159. A local-operator worker shares one CLI session bridge among its runs

Date: 2026-12-30

Status: accepted. Amends the tier scope and the bounds of
[ADR 0140](0140-cli-sessions-are-turn-mapped-model-providers-behind-a-per-run-mcp-bridge.md).


## Context

ADR 0140 let a foreground run use the operator's Claude Code or Codex login as its model, and
kept workers out, because a worker serves many runs from a shared host while a login belongs to
one person. Chat agents and queued runs need a worker, so an operator with a login and no API key
could not have them.

[ADR 0126](0126-coding-agents-are-durable-workers-and-batch-qualification-is-tier-scoped.md)
already admits a worker under `local-operator` that runs that person's coding agents. There the
host, the login and the declarations belong to one person, so the reason to refuse does not hold.

A bridge that lives for one run can leave its bounds to that run. One that lives for weeks
cannot. A cancelled turn left its vendor process running for up to an hour, nothing limited how
many processes could wait at once, and a hung CLI held its turn until the run's timeout. Hangs
are common: 2 of 13 calls on 2026-12-30, before this change.


## Decision

**Scope.** A worker under `local-operator` may use `behavior.provider=claude-code` or `codex`.
Every other tier refuses at start and names the setting. A worker without a vendor login refuses
at start too. What the vendor prints about the login is dropped, because it can name an account.

**One bridge serves all of a worker's runs.** A turn finds its session by the ids of the tool
calls it answers, which only that session issued, so runs cannot reach each other's sessions. The
bridge ends every session when the worker stops, for whatever reason.

**A turn is bounded, and a cancelled turn ends its session.** The bound is
`behavior.options.timeout_ms`, at most 30 seconds less than the run timeout, so the run learns why
its turn failed before the worker cancels the call.

**A silent session is started again once.** A session that has sent nothing for half a turn is
ended, and the turn starts again from the conversation so far. This is safe because the CLI has
no tools of its own: a session that has asked for nothing has done nothing. One that has sent
text is left until the turn's bound.

**Live sessions are limited** to the larger of 8 and the execution capacity. A new session beyond
the limit ends the one that has waited longest for a tool result. That run loses no work; its next
turn starts a session from the conversation so far. A session that is answering is never ended
for another.

**Events go to the log and a counter.** Each names its run. They are not in the action record,
which needs a principal and an agent that a shared bridge does not know.


## Consequences

Everyone who can queue a run or mention an agent spends the operator's login. The guide says so,
and that the vendor's terms for such use are the operator's to check.

A foreground run keeps ADR 0140's bounds, and gains the cancellation and the login check.


## Alternatives rejected

**Baikai's batch CLI providers.** They take text and return text, so an agent with tools could not
use them, and [ADR 0040](0040-response-options-and-foreground-launches-have-separate-authority.md)
keeps them out of the background path.

**A bridge for each run.** The worker would have to route each model call to its run's bridge,
while matching by call id already keeps runs apart.

**Fail a silent turn and let the workflow retry.** Each retry spends one of the attempts a turn
has, and a conversation turn that runs out of them gets no reply.
