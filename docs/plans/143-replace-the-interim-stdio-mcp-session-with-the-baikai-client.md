---
id: 143
slug: replace-the-interim-stdio-mcp-session-with-the-baikai-client
title: "Replace the interim stdio MCP session with the Baikai client"
kind: exec-plan
created_at: 2026-11-30T22:12:18Z
intention: "intention_01kw53nehwen9v95r1bw217p8n"
master_plan: "mori://shinzui/baikai/masterplans/6-mcp-support-across-the-agent-stack"
provenance:
  created_by:
    model: "claude-fable-5-2"
    harness: "claude-code"
    at: 2026-11-30T22:12:18Z
  revisions:
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-01T22:21:11Z
      mode: "implement"
      note: "Stdio provider moved onto the Baikai stream client and the shared provider construction; M1-M3 implemented"
---

# Replace the interim stdio MCP session with the Baikai client

## Purpose / Big Picture

An operator's stdio binding reaches a local Model Context Protocol (MCP) server whether that server speaks the July 2026 protocol or an earlier handshake. Today the binding works only with handshake-era servers. Agent authors and operators change nothing in their declarations or tools catalog. The proof is a fixture server that rejects `initialize`: an approved tool on it is discovered, called during a Skill run and recorded, alongside the existing handshake-era fixture.

## Progress

- [x] M1. Shikigami builds against the released Baikai stream transport and opens the existing fixture through it. (2026-12-01)
  - The cohort already pins `baikai-mcp` 0.1.0.1 (plan 142, c5329050), whose `Baikai.Mcp.Transport.Stream` and `connectMcpStream` are the stream transport; tag `baikai-mcp-0.1.0.1` peels to `b1ac84cdc5e666a2d9303c0756f1f67341590820`. `openStdio` in `shikigami-core/local-host/Shikigami/Capability/Mcp/Local.hs` keeps the process start, environment filter, process group and stop sequence and hands the pipes to `connectMcpStream` with the default detect profile, the sixty-second request timeout and a ten-page discovery limit. The continuation limit is Baikai's default of four rounds; an exhausted limit or an uncertain call ends the loop and reaches the execution owner.
- [x] M2. The stdio provider reaches a modern-only and a handshake-era fixture and keeps approved-tool verification, results and records. (2026-12-01)
  - Stdio and remote providers share `Shikigami.Capability.Mcp.Provider` (`leaseMcpTools`, `mcpAuthorityHook`, `appendMcpCalled`). `mcpBindingRevisionInput` and the `mcp-v1-` revision are unchanged; the golden revision test passes. `shikigami-core-test`, "stdio MCP bindings" (6 cases, `shikigami-core/test/Shikigami/StdioMcpSpec.hs`), runs the test binary as a stdio server (`shikigami-core/test/Shikigami/McpStdioFixture.hs`). On the handshake-era fixture the first requests are `server/discover` then `initialize`, and `echo` returns exactly `textToolOutput "hello"`, the old provider's output. On the modern-only fixture there is no `initialize`, every request carries `_meta` with the protocol version, and `echo` is called once with the model's arguments. A drifted approved schema is refused at acquisition in both eras with no call, and the server process is gone. A denied invocation sends no `tools/call`. A cancelled slow call reaches the server as `notifications/cancelled` and release stops the process. Operator discovery lists both eras without calling a tool. `verifyDiscoveredTools` also refuses a duplicated or client-refused approved tool.
  - Durable: `shikigami-core-postgres-test`, "a durable Skill calls a stdio observation and replays without starting the server", calls the modern fixture once through the ordinary agent workflow and execution driver; replaying the execution child and parent starts no server process, acquires no provider and calls no model. The full PostgreSQL suite passes, 564 of 564 tests, with `--num-threads=1`.
- [x] M3. The hand-written client is removed and the local regression and operator guide reflect both eras. (2026-12-01)
  - The hand-written JSON-RPC loop, `McpSession`, `openMcpSession` and the `initialize` constant are gone; `discoverStdioMcp` serves `shikigami-local mcp`, which now prints the negotiated era and any client-refused descriptor. The module header, `docs/user/declared-tools.md`, `docs/capabilities/declared-tools.md` and ADR-65 describe both eras.
  - Live regression with scratch tool directories and a scratch `XDG_CONFIG_HOME`: `mcp-server-git` v2026.11.27 negotiates `modern 2026-07-28` and keeps revision `mcp-v1-sha256-234e415b…`; v2026.6.16 with `mcp` 1.28.1 answers the probe with `-32602` and negotiates `legacy 2025-11-25`. One Skill turn through `mcpToolProvider` with a scripted model called `overlay__mcp-git__git_status` on each, observed keiro's real `git status`, and recorded `tool.called admitted mcp.git` at acquisition and `tool.called admitted mcp.git git_status` for the call.
  - `cabal build all` builds every component except the already-broken `workspace-linux-fixture` prototype. `shikigami-core-test` runs 843 tests; its 22 failures are the known timing-sensitive TypeSafe cases.

## Surprises & Discoveries

- **2026-12-01.** The current `mcp-server-git` (v2026.11.27) already speaks the July 2026 revision, so the plan 142 regression server is no longer handshake-era. A real handshake-era server needed an older release: v2026.6.16 crashes at start with the newest `mcp` SDK (`'Server' object has no attribute 'list_tools'`), and runs with the SDK of its own time, `mcp` 1.28.1, where it rejects `server/discover` with `-32602` and accepts the fallback handshake.

`shikigami-core/local-host/Shikigami/Capability/Mcp/Local.hs` opens every session with `initialize` at protocol version `2025-06-18`. The July 2026 release removed that handshake, and its compatibility matrix says a handshake-only client fails against a server that supports only the new release. The failure is already reported with the server's own error text, so an operator can see the cause today. The module's header says the session exists so that Baikai's client can replace it. [Compatibility matrix](https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning) · [stdio transport](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/stdio)

## Decision Log

- **2026-12-01.** A stdio binding approves only the input schema. The provider passes the offered descriptor with the operator's description and without its output schema, so Baikai validates no output against an unapproved contract and the `mcp-v1-` revision stays unchanged. A call sends only the tool name and arguments (header mirrors apply to HTTP only), so substituting the description cannot cause descriptor drift.
- **2026-12-01.** `mcpToolProvider` now takes the run's `McpHost` with its `Authority`, like the remote provider, so every stdio discovery page and call is decided before it is sent. Acquisition and calls record `transport` and, at acquisition, the negotiated `era`. An `isError` result now reaches the model as an error tool result with its blocks, as remote results do, instead of a `ToolRunFailed` text.

- **2026-11-30.** Replace the interim session with the shared Baikai client instead of adding a second era implementation here. Shikigami keeps starting, confining and stopping the server process and hands its pipes to the client.
- **2026-11-30.** Start after the [remote provider plan](142-run-approved-remote-mcp-tools-through-the-existing-declared-tool-provider.md) is complete, so stdio and remote bindings share one provider construction and one result projection.

## Outcomes & Retrospective

Completed 2026-12-01. A stdio binding now reaches MCP servers of either protocol era with no change to declarations or tools files, and stdio and remote bindings share one provider construction, so authority, verification, results and records behave the same over both transports. Shikigami still owns the server process. Existing bindings keep their `mcp-v1-` revisions. No friction was recorded under this plan.

## Context and Orientation

`shikigami-core/local-host/Shikigami/Capability/Mcp/Local.hs` holds the whole stdio path. `openMcpSession` starts the bound command in the workspace root with a filtered environment and its own process group, performs the handshake, lists up to ten pages of tools and returns an `McpSession` record of the discovered tools, a call function and a close action. Every request waits at most sixty seconds. `mcpToolProvider` opens a session at acquisition, refuses when `verifyDiscoveredTools` from `shikigami-core/src/Shikigami/Capability/Mcp.hs` reports a difference from the approved tools, offers the approved tools, renders text content for the model and appends a `tool.called` record. `mcpBindingRevision` digests the binding. The module is used by `shikigami-agent/src/Shikigami/Agent/Command/Local.hs` and `shikigami-agent/src/Shikigami/Agent/Trust.hs`, listed in `shikigami-core/shikigami-core.cabal` and tested from `shikigami-core/test/Shikigami/DeclaredToolsSpec.hs`.

Baikai's `baikai-mcp` package provides the replacement. Its stream transport takes caller-supplied input and output streams, probes the server with `server/discover` and falls back to `initialize` when the server is handshake-era. Read its plan and the released module documentation before choosing bounds. [Stream transport](mori://shinzui/baikai/plans/106-mcp-stream-transport-for-caller-owned-stdio-servers) · [Client core](mori://shinzui/baikai/plans/30-mcp-transport-and-json-rpc-client-core) · [Tool module](mori://shinzui/baikai/plans/31-mcp-tool-discovery-and-invocation)

Two local decisions constrain the change. The binding revision identifies the approved tool contract, and declared tools carry their authority through one decision for every host. [Binding revision](../adr/0065-mcp-provider-revisions-bind-the-approved-tool-contract.md) · [Declared-tool authority](../adr/0127-declared-tools-carry-their-authority-and-reach-each-host-through-one-decision.md)

## Plan of Work

**M1 — Adopt the release.** Verify the Hackage archive and matching tag for the Baikai release that contains the stream transport, then build with it. Keep process start, environment filtering, the process group and the shutdown sequence in `openMcpSession`. Replace the hand-written request loop with a Baikai connection over the two pipes, permitting both the modern profile and the handshake fallback. Carry the existing sixty-second call timeout and ten-page discovery ceiling into the client's limits. The existing handshake-era fixture must pass unchanged.

**M2 — Both eras through one provider.** Build the stdio provider with the same construction the remote provider plan introduced, so descriptor verification, the adapter and result projection are shared. Keep `mcpBindingRevisionInput` and the `mcp-v1-` revision unchanged so pending runs still bind to their saved revision. Keep the refusal on any difference between discovered and approved tools, the approved descriptions and schemas shown to the model, and the `tool.called` record fields. A text-only tool must produce the same model-visible text as before. Apply the current authority check before each discovery page and each call through the client's per-send hook. Give interim `input_required` results a finite continuation limit and report an exhausted limit or an uncertain call to the execution owner. Add a fixture server that rejects `initialize` and requires per-request `_meta`.

**M3 — Remove the interim client.** Delete the hand-written JSON-RPC code and the `initialize` constant, and keep `McpSession` only if a caller still needs it. Update the module header, the declared-tools guide and the capability page to say which protocol eras a stdio binding supports.

## Concrete Steps

From the Shikigami repository root:

```bash
nix develop --command cabal build all
nix develop --command cabal test shikigami-core:shikigami-core-test --test-show-details=direct
nix develop --command cabal test shikigami-core:shikigami-core-postgres-test --test-options='--num-threads=1'
```

If a durable body changes, follow `docs/workflow-versioning.md` and run the repository's upgrade gate against the pre-change commit.

## Validation and Acceptance

Run the declared-tools suite against two stdio fixtures. On the handshake-era fixture the server sees `initialize` after a failed or unanswered probe and the approved tool returns the same text as before this change. On the modern-only fixture the server sees no `initialize`, every request carries `_meta`, and the approved tool is called exactly once. A fixture whose discovered schema differs from the approved one is refused at acquisition in both eras. Cancel a slow call and assert the server received `notifications/cancelled` and the process was stopped at release. A saved accepted result replays with no server process started. A binding saved before this change resolves to the same revision.

## Idempotence and Recovery

A failed acquisition stops the process and publishes no tools. Shikigami starts a fresh process for each lease and never restarts one in the middle of a lease. Reverting the dependency bound restores the interim session until M3 removes it.

## Interfaces and Dependencies

This plan owns the stdio provider and its fixtures. Baikai owns framing, era detection, cancellation and limits. The hard prerequisites are a tagged Baikai release containing the stream transport, which includes the client core and tool module, and the completed [remote provider plan](142-run-approved-remote-mcp-tools-through-the-existing-declared-tool-provider.md). The coordinating plan lists this work as C9. [MasterPlan](mori://shinzui/baikai/masterplans/6-mcp-support-across-the-agent-stack)

Revision (2026-12-01, claude-opus-5-5). Implemented M1–M3: the stdio provider runs on Baikai's stream client through the construction shared with remote bindings, with fixtures for both eras, a durable replay, and live regressions against current and handshake-era `mcp-server-git`. Recorded the output-schema, per-send authority and record decisions.
