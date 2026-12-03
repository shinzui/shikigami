---
type: "Capability"
title: "Declared CLI and MCP tools"
description: "Attach exact CLI argument patterns or approved MCP tools to the agent declaration and record admitted and refused calls."
capabilityId: "CAP-35"
provider: "mori://shinzui/shikigami"
status: "shipped"
stability: "experimental"
since: "unreleased"
packages: ["shikigami-agent", "shikigami-core"]
interface: ["Agent.tools", "schema/Tools.dhall", "shikigami-local tools", "shikigami-local mcp"]
tags: ["tools", "authority"]
generated:
  by: "process:claude-code"
  at: "2026-12-03T18:00:00Z"
requires: ["CAP-33"]
evidence:
  - kind: test
    resource: "shikigami-core/test/Shikigami/DeclaredToolsSpec.hs"
    proves: "Argument patterns, operator ceilings and executable invocation."
  - kind: test
    resource: "shikigami-core/test/Shikigami/StdioMcpSpec.hs"
    proves: "Stdio MCP through the Baikai client in both protocol eras: drift refused at acquisition, a denied call sends nothing, cancellation reaches the server."
  - kind: test
    resource: "shikigami-core/test/Shikigami/RemoteMcpSpec.hs"
    proves: "Remote binding validation and revision, authority before every send, credential rejection, schema drift, bounded results and cancellation."
  - kind: test
    resource: "shikigami-core/test-postgres/Shikigami/RemoteMcpWorkflowSpec.hs"
    proves: "A durable Skill calls a remote or stdio observation once and replays it with the server offline; a changed binding or revoked grant sends no call."
  - kind: example
    resource: "agents/repo-inventory-coder.dhall"
    proves: "CLI tools requested by a coding-agent declaration."
---

# Declared CLI and MCP tools

## Provides

The declaration names executable and argument patterns or a subset of an operator-bound MCP server’s tools. The Skill tool loop, coding-agent gate and durable CLI step apply the tool policy at the call boundary. A durable CLI step may run a granted mutation. The record distinguishes refused and admitted calls.

## Adopt

Start with [declared tools](../user/declared-tools.md). Inspect CLI resolution with `shikigami-local tools` and check MCP schemas with `shikigami-local mcp`. A stdio binding reaches July 2026 servers and handshake-era servers alike; a remote binding chooses its profile. A server binding and its approved schemas belong in the operator’s tools file.

Requires [CAP-33](local-operator-runs.md).

## Evidence

- [DeclaredToolsSpec.hs](../../shikigami-core/test/Shikigami/DeclaredToolsSpec.hs) covers argument patterns, operator ceilings and executable invocation.
- [StdioMcpSpec.hs](../../shikigami-core/test/Shikigami/StdioMcpSpec.hs) covers stdio servers of both protocol eras through the Baikai client.
- [RemoteMcpSpec.hs](../../shikigami-core/test/Shikigami/RemoteMcpSpec.hs) covers remote binding validation, its revision and the per-send authority check.
- [RemoteMcpWorkflowSpec.hs](../../shikigami-core/test-postgres/Shikigami/RemoteMcpWorkflowSpec.hs) covers durable replay without the server and refusal of a changed binding or revoked grant.
- [repo-inventory-coder.dhall](../../agents/repo-inventory-coder.dhall) covers CLI tools requested by a coding-agent declaration.

## Limits

The hosts have different enforcement capabilities. A Codex coding step can take approved MCP tools and refuses declared shell commands. Durable Skill overlays admit observations. Declared tools require the local-operator tier. An MCP server is bound over stdio or at a remote HTTP endpoint. Only a Skill uses a remote binding, and only for observations. A coding agent, Flow or Playbook that requests a remote server is refused. Every request to a remote server is authorized first.

A denied invocation of a durable overlay tool is recorded as uncertain, not refused. The observation is retried to its attempt limit, each attempt rechecking authority and sending nothing, and the execution then parks unresolved for its owner instead of failing ([plan 142](../plans/142-run-approved-remote-mcp-tools-through-the-existing-declared-tool-provider.md)). Remote credentials are environment-variable references; delegated OAuth is not supported.
