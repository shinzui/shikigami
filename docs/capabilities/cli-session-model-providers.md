---
type: "Capability"
title: "CLI sessions as governed Skill model providers"
description: "Use the local operator's Claude Code or Codex login as a Skill's model while every action it takes stays a Shikigami tool call."
capabilityId: "CAP-40"
provider: "mori://shinzui/shikigami"
status: "shipped"
stability: "experimental"
since: "unreleased"
packages: ["shikigami-core", "shikigami-agent"]
interface: ["behavior.provider=claude-code", "behavior.provider=codex", "Shikigami.Behavior.CliSession", "shikigami-local mcp-bridge"]
tags: ["local-operator", "providers", "authority"]
generated:
  by: "process:claude-code"
  at: "2026-12-19T12:00:00Z"
requires: ["CAP-3", "CAP-33", "CAP-38"]
evidence:
  - kind: test
    resource: "shikigami-core/test/Shikigami/CliSessionSpec.hs"
    proves: "Against a fake CLI: turn mapping, gathered parallel calls, unknown-tool and unconfined refusals, restart from the transcript, crash, deadline, output-bound and idle endings with process-group teardown, and refusal of options a session cannot honor. A gated probe drives the real Claude Code and Codex CLIs."
  - kind: module
    resource: "shikigami-agent/src/Shikigami/Agent/CliSession.hs"
    proves: "Only the local-operator tier composes the bridge, and the record carries session start, restart and end without prompt or output text."
  - kind: guide
    resource: "docs/user/local-operator.md"
    proves: "Prerequisites, what is switched off, the record entries and the limits."
---

# CLI sessions as governed Skill model providers

## Provides

A local-operator run or worker can set `behavior.provider` to `claude-code` or `codex`. The vendor CLI then does the Skill's reasoning under the operator's own login, with no API key. Its built-in tools, user settings, hooks, other MCP servers and instruction files are switched off. A per-run bridge serves it exactly the run's frozen tool menu over MCP, through the `shikigami-local mcp-bridge` relay on a private Unix socket. Each tool call the CLI makes ends one model turn. The durable executor then runs the call as an ordinary tool operation, with its own authority decision, action-record entry, attempt and receipt. A foreground run's record adds `cli-session.started`, `cli-session.restarted` and `cli-session.ended`, never prompt or output text. A worker shares one bridge among its runs, limits each turn and the sessions alive at once, starts a silent session again once, and reports sessions in its log and the metric `shikigami.cli_session.ended`. A session that reports any other tool, or starts a command, file change or web search, ends as `unconfined` and fails the turn.

## Adopt

Follow [Your Claude Code or Codex login as the model](../user/local-operator.md#your-claude-code-or-codex-login-as-the-model): log the vendor CLI in, keep `shikigami-local` reachable, and run `shikigami agent run --set trust.tier=local-operator --set behavior.provider=claude-code`. For queued runs and chat mentions, follow [A worker on your login](../user/local-operator.md#a-worker-on-your-login). [ADR 0159](../adr/0159-a-local-operator-worker-shares-one-cli-session-bridge-among-its-runs.md) records the worker's scope and bounds. [ADR 0140](../adr/0140-cli-sessions-are-turn-mapped-model-providers-behind-a-per-run-mcp-bridge.md) records the turn mapping and its tier scope.

Requires [CAP-3](program-and-skill-execution.md), [CAP-33](local-operator-runs.md) and [CAP-38](run-action-record.md).

## Evidence

- [CliSessionSpec.hs](../../shikigami-core/test/Shikigami/CliSessionSpec.hs) covers turn mapping, gathered calls, refusals, restart, cancellation, silent sessions, the session limit, the login check, the session bounds and process-group teardown against a fake CLI. Its probe, enabled with `SHIKIGAMI_CLI_PROBE=1`, drives the real vendors.
- [Agent/CliSession.hs](../../shikigami-agent/src/Shikigami/Agent/CliSession.hs) composes the bridge only under the local-operator tier and appends the session entries to the record.
- [danwa-distribution's test](../../packs/danwa-distribution/test/Main.hs) runs the shipped worker with a stand-in CLI: it refuses another tier and a missing login, and answers a queued Skill.
- [cli-login-worker.md](../evidence/plan-183/cli-login-worker.md) records agents answering in Danwa threads on real logins.
- [local-operator.md](../../docs/user/local-operator.md) covers the prerequisites, the confinement and the limits.

The tier refusals and the real Claude Code runs that committed on the central site are recorded in [plan 144](../plans/144-run-claude-code-and-codex-as-governed-skill-model-providers-through-a-per-run-mcp-bridge.md) ("Milestone 3 evidence"). [CommandSpec.hs](../../shikigami-workers/test/Shikigami/Workers/CommandSpec.hs) covers the worker's tier refusal; no automated test covers the one in `shikigami agent run`.

## Limits

Only the local-operator tier composes a CLI session, in `shikigami agent run` and in a worker. Other tiers refuse before the run or the worker starts, naming the tier. In a worker, everyone who can queue a run spends the operator's login. On macOS a session gets process-group teardown, a cleared environment, an enforced deadline and bounded output, but no kernel sandbox; the vendor's own flags switch its tools off. `maxModelTurns` counts the CLI's tool calls. Usage arrives once per session, at its final turn. `response_format`, `temperature`, `thinking`, `top_p`, `seed` and `stop_sequences` are refused. After a vendor upgrade the flags must be requalified with the probe.

The same run on an enrolled machine (`--site machines:<name>`, [CAP-39](enrolled-machine-daemons.md)) has been rehearsed on one Mac over loopback. Plan 144's Milestone 4 stays open until the operator's run against a second real Mac, which is plan 122's real-use gate.
