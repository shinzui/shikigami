# 0140. CLI sessions are turn-mapped model providers behind a per-run MCP bridge

Date: 2026-12-02

Status: accepted. Its tier scope and bounds are amended by
[ADR 0159](0159-a-local-operator-worker-shares-one-cli-session-bridge-among-its-runs.md), which admits
a `local-operator` worker.


## Context

An operator with a Claude Code or Codex subscription has a model login but often no API key.
Shikigami's Skill behaviors reach a model only through a Baikai `ApiProvider`, and every tool
call they make is decided by the run's authority and recorded
([ADR 0123](0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md)).
A vendor CLI is an agent loop of its own: it calls its own tools and returns when it is done.

[ADR 0040](0040-response-options-and-foreground-launches-have-separate-authority.md) keeps
batch coding CLIs out of the background response path until a batch adapter proves descendant
cancellation, enforced deadlines, bounded output and confinement.
[ADR 0126](0126-coding-agents-are-durable-workers-and-batch-qualification-is-tier-scoped.md)
admits coding agents, which run a CLI against the worktree, under `local-operator` only.
Neither covers a CLI used as the model while Shikigami keeps the tools.

Plan
[144](../plans/144-run-claude-code-and-codex-as-governed-skill-model-providers-through-a-per-run-mcp-bridge.md)
probed both vendors (Claude Code 2.1.334, codex-cli 0.172.0). Each can run with every built-in
tool off and a single MCP server, and reports in a machine-readable event what tools a session
has.


## Decision

**Turn mapping.** A CLI session is a model provider for the custom Baikai API
`shikigami.cli-session/1`. Each `complete` call is one model turn. The CLI's MCP `tools/call`
requests end the turn with stop reason `ToolUse` and the calls as tool-use blocks. Calls that
arrive within 150 ms are gathered into one turn, in arrival order. The next turn's trailing
tool results answer the blocked calls, and the session continues until it calls again or
finishes. A session is matched to a turn by the call ids the bridge generated. The tool loop,
authority, approvals and record stay with the run's harness, unchanged.

**Transport.** A per-run bridge serves each session its own Unix socket in a `0700` directory
under `$XDG_RUNTIME_DIR/shikigami` or the temporary directory, checking the peer's uid. The CLI
starts `shikigami-local mcp-bridge --socket <path>` as its only MCP server, which relays its
standard streams to the socket. The bridge lists exactly the run's tools.

**Confinement.** The CLI runs in an empty working directory, in its own process group, with a
cleared environment and no credential from the operator's shell; it uses the vendor's own
login. Built-in tools, user and project settings, hooks, other MCP servers, instruction files
and persistence are switched off by flags. Every session proves this again: a Claude Code
`init` event naming another tool, or a Codex command, file-change or web-search item, ends the
session as `unconfined` and fails the turn. Options a CLI cannot honor (`response_format`,
`temperature`, `thinking`, `top_p`, `seed`, `stop_sequences`) are refused before a session starts.

**Bounds and recovery.** A session ends at the run's deadline, after 60 minutes, after 15 idle
minutes, or past 4 MiB of output; its whole process group is signalled. A turn whose session
was lost starts a new session from the conversation so far, rendered as a transcript, and
records `cli-session.restarted`. The bridge never resumes a vendor session. A bridge left by a
dead process is swept, and its process groups killed, at the next open. Usage arrives once per
session and is attributed to its final turn.

**Tier scope.** Only `shikigami-agent-run` under `local-operator` composes the bridge. Other
tiers refuse before any reservation, naming the tier, and `shikigami-worker` refuses the setting
at start. The record carries `cli-session.started`, `cli-session.restarted` and
`cli-session.ended`, never prompt or output text.

This amends ADR 0040: a CLI session is not a batch adapter. It returns no work product, holds no
tool and edits nothing, so the batch gate does not apply to it, and the background response path
still admits no batch CLI. It amends ADR 0126 by adding a second CLI use admitted only under
`local-operator`, for the same reason: the operator's own login and machine are at stake.


## Alternatives rejected

**Run the CLI as a coding agent.** Its own tools would edit the worktree under the vendor's
rules, outside the run's authority and record. ADR 0126 already provides that, and it is a
different trust decision.

**One CLI turn per model turn, restarting for every tool result.** Each turn would replay the
whole conversation as a prompt and pay the vendor's start-up cost, and the CLI's own context
caching would be lost. Restarting is kept only for recovery.

**Pass an API key to the CLI.** That is the HTTP provider path that already exists. The
provider exists for logins, and a key in the operator's shell would silently replace the login.

**Admit it in workers.** A worker serves many runs from a shared host; a vendor login is the
operator's, and the confinement evidence covers one operator's machine.
