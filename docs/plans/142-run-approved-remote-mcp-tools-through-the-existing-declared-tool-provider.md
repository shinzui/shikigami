---
id: 142
slug: run-approved-remote-mcp-tools-through-the-existing-declared-tool-provider
title: "Run approved remote MCP tools through the existing declared tool provider"
kind: exec-plan
created_at: 2026-11-30T21:32:24Z
intention: "intention_01kw53nehwen9v95r1bw217p8n"
master_plan: "mori://shinzui/baikai/masterplans/6-mcp-support-across-the-agent-stack"
provenance:
  created_by:
    model: "gpt-6.2-astra"
    harness: "codex-cli"
    at: 2026-11-30T21:32:24Z
  revisions:
    - model: "claude-opus-5-5"
      harness: "claude-code"
      at: 2026-12-01T06:36:09Z
      mode: "implement"
      note: "Remote binding, provider, host wiring, tests and operator docs; packaged-release qualification pending baikai-mcp 0.1.0.1"
---

# Run approved remote MCP tools through the existing declared tool provider

## Purpose / Big Picture

An agent declaring `McpTools { server = "echo", tools = ["echo"] }` can call the operator's remote HTTPS observation tool during a Skill run and receive its result. The operator chooses the endpoint, transport profile and credential reference in the tools catalog. Agents use the existing declaration syntax. The representative proof is a local protected HTTP fixture, a scripted model, and a recorded admitted or refused action.

## Progress

- [x] M1. Shikigami solves against released producers and its operator catalog can distinguish remote and stdio bindings. (2026-12-01)
  - `remoteMcp` bindings are validated on load, an old two-field tools file still loads, the stdio `mcp-v1-` revision is pinned by a golden test, and remote bindings use `mcp-v2-`. The cohort moves to index `2026-12-01T09:29:02Z`: Baikai 0.11 / Claude 0.7.3.1 / OpenAI 0.7.4.0 / agent 0.3.0.0, Shikumi 0.5.1.1 and tools 0.5.0.0, and released `baikai-mcp` 0.1.0.1 with its `crypton-ram` flag on. No dependency override remains for it (FRIC-133 is resolved by that release). Kioku keeps a scoped `allow-newer` (FRIC-134). Baikai Claude 0.7.3.1 swaps `claude` for `claude-hs`, which retires the `claude:http-client-tls` exception. The frozen export in `nix/qualification` holds 360 runtime packages, and `docs/dependency-cohort.md` records the stage with its tags. `cabal build all` builds every component except `workspace-linux-fixture`, whose `Adaptive.hs` already fails at HEAD because it predates the `EvidenceHost` argument added in 44a26ec2. `shikigami-core-test` runs 836 tests with 22 failures; HEAD in a clean worktree ran 819 with 23. Every failure is a timing-sensitive TypeSafe provider case that also fails or varies at HEAD.
- [x] M2. Authorized discovery and invocation run through a bounded remote lease and preserve approved descriptors and results. (2026-12-01)
  - `Shikigami.Capability.Mcp.Remote` passes 10 provider cases in `shikigami-core-test`, "remote MCP bindings", against a loopback 2026-07-28 fixture. The cases cover two-page discovery with one call and a bearer on every request, and no sentinel in the record. A denied connect sends zero requests. A grant revoked before page 2 leaves exactly `server/discover` and one `tools/list`. A denied invoke sends zero `tools/call`. The provider refuses input drift, a missing tool and an unset credential, the last with zero requests. A timeout, an oversize reply or an output-schema violation each ends the loop after exactly one call. An `isError` result stays model-visible. Cancellation returns within 0.3 s and the lease still releases.
- [x] M3. One-off and durable Skill fixtures prove admission, failure, cleanup and recovery through the ordinary execution path. (2026-12-01)
  - One-off: `behavior tools`, "a Skill calls a remote MCP observation by its overlay name…", runs `runBehavior` under `withCapabilityOverlays` with a scripted model. `overlay__mcp-echo__echo` is advertised with the operator's description, the fixture receives native `echo` with the model's arguments, and the structured result is on the second turn. Coding agents, Flows and Playbooks refuse remote bindings (`RemoteMcpUnsupportedForHost`). The operator guide and host matrix are in `docs/user/declared-tools.md`.
  - Durable: `shikigami-core-postgres-test`, "remote MCP durable Skill" (`shikigami-core/test-postgres/Shikigami/RemoteMcpWorkflowSpec.hs`), runs the ordinary agent workflow and execution driver with the remote provider. A Skill calls the observation once (one native `tools/call` with the model's arguments) and succeeds. With the endpoint gone, the execution child replays `Completed` with the same result and the parent the same terminal, with no provider acquisition and no model call. Pending tool work under a binding whose revision changed fails with zero calls. Pending tool work under a revoked invoke grant sends zero calls, and every bounded attempt is decided afresh and denied (see Surprises for the Unresolved outcome). The full PostgreSQL suite passes, 563 of 563 tests, with `--num-threads=1`.
  - Credentials: "a credential the server rejects refuses acquisition after its first request" — a 401 ends acquisition after `server/discover`, and the token is absent from the record.
  - Stdio regression: with `mcp-server-git` v2026.11.27 installed in a scratch tool directory and a scratch `XDG_CONFIG_HOME`, `shikigami-local mcp git --workspace mori://shinzui/keiro` lists `git_status` as `approved-schema-changed` against a placeholder schema and `approved` once the reported schema is approved (revision `mcp-v1-sha256-234e415b…`), with the 13 other tools `not approved`. One Skill turn through the stdio provider under `withCapabilityOverlays`, with a scripted model, called `overlay__mcp-git__git_status`; the next turn observed keiro's real `git status` ("On branch master … nothing to commit, working tree clean"), and the record holds `tool.called admitted mcp.git git_status`.

## Surprises & Discoveries

- **2026-12-01.** Released `baikai-mcp` 0.1.0.0 cannot build in this cohort. crypton 1.1 moved `ByteArrayAccess` to `ram`, and the package imports it from `memory` (FRIC-133). The producer released 0.1.0.1 with an automatic `crypton-ram` flag, which Shikigami now selects. Kioku 0.14.0.0 caps Baikai below 0.11. It compiles unchanged under a scoped `allow-newer` (FRIC-134).
- **2026-12-01.** The released adapter covers every M2 need. `mcpToolNamed` accepts a caller-chosen name and descriptor, so the operator's description replaces the server's in the descriptor before binding. `McpRequestHook` runs before every send, including each page and continuation round, which makes it the per-operation authority check. Shikumi's default policy already ends the loop on uncertain, unfinished and contract-breaking calls, so Shikigami adds no outcome policy of its own.

- **2026-12-01.** A denied invocation of a durable overlay tool is recorded as uncertain, not refused. `guardCapabilityTool` throws a `ShikumiError` on an authority denial, and `Shikigami.Execution.Executor.dispatchTool` marks any thrown tool error unknown. The repeatable observation is therefore retried to its attempt limit, each attempt rechecking authority and sending nothing, and the execution parks `Unresolved` for its owner instead of failing. This predates plan 142 and applies to every overlay tool. Changing it alters durable outcome classification, so it is left for a follow-up rather than changed here.
- **2026-12-01.** Durable model selection admits only HTTP APIs or the `stub` API (`Shikigami.Decision.ModelCatalog.modelBinding`), and terminal output must carry the provider's assistant header. The durable fixture therefore scripts the stub provider in the run's private registry, starting from its real response.

[Plan 128](128-let-agents-declare-cli-tools-and-mcp-servers-with-authority-attached-to-the-declaration.md) already delivered declaration, grant, local stdio discovery and tool dispatch. The narrow local session returns raw JSON and discovery currently holds the native name and input schema. Check the released adapter against the richer output, output-schema and cancellation requirements before binding it to that interface.

## Decision Log

- **2026-12-01.** Keep `McpBinding` and its `mcp-v1-` digest unchanged. Add a separate `RemoteMcpBinding` under `remoteMcp`, with `mcp-v2-` over domain `shikigami.mcp-remote-binding/1`. The digest covers server, endpoint, profile, limits and the approved input and output schemas, and excludes credential references. `McpServerBinding` joins the two transports for `checkMcpRequests`. Hosts that run only stdio use `stdioMcpOnly`, which refuses a remote server by name.
- **2026-12-01.** `schema/Tools.dhall` adds `remoteMcp` with defaults. `Catalog::{…}` files are unaffected, and a literal two-field file loads through the earlier codec. The provisional `tools-ceiling` surface is re-pinned with a remote-binding corpus entry (`api-baseline/corpus/tools/remote-mcp-binding.dhall`). ADR-65 records the remote-binding contract.
- **2026-12-01.** Credentials are references to environment variables, resolved through Baikai's `staticCredentialHook` on every send. This matches the stdio binding's `environment` names. Delegated OAuth is left for a later plan, because no operator flow exists to run it.
- **2026-12-01.** Approved remote tools must be `Observation`, and the binding approves an optional output schema. The provider refuses any offered output schema that differs from it, so Baikai's output check uses only an approved contract.
- **2026-12-01.** The request hook checks `connect_provider` at the binding's revision for connect, handshake and each page, and `invoke_tool` for every `tools/call` send. The overlay's own invoke guard also runs, so an invocation is decided twice, once at the tool boundary and once at transmission. The duplicate decision is accepted as the cost of a fresh check at the wire.

- **2026-11-30.** Use the existing declared-tools provider and operator catalog. Keep local stdio available. The active host scope here is remote observations in the Skill overlay path. Vendor-managed coding-agent launches and durable CLI step execution have their own transport and admission rules. Unsupported remote bindings in other hosts must receive an explicit refusal.

## Outcomes & Retrospective

Completed 2026-12-01. A Skill can call an operator-approved remote HTTPS observation by the declaration syntax it already used for stdio servers. The operator binds the endpoint, profile, credential reference, limits and approved contracts in `remoteMcp`. The provider checks authority before every send, refuses drift, and releases its connection with the lease. Durable runs replay an accepted result with the endpoint offline. Other hosts refuse remote servers by name. The stdio path keeps its revisions and still calls a real server.

Shikigami adopted the released producers in commit c5329050: Baikai 0.11 with `baikai-mcp` 0.1.0.1, and Shikumi 0.5.1.1 with `shikumi-tools` 0.5.0.0. FRIC-133 (`baikai-mcp` 0.1.0.0 against crypton 1.1) is resolved by the producer's 0.1.0.1 release. FRIC-134 (Kioku 0.14.0.0 caps Baikai below 0.11) stays logged: the scoped `allow-newer` holds until a Kioku release widens its bounds.

Left open: a denied durable overlay invocation is parked as uncertain rather than refused (Surprises). Delegated OAuth credentials remain for a later plan.

## Context and Orientation

`schema/Tools.dhall` and `shikigami-core/src/Shikigami/Capability/Declared/Catalog.hs` own declaration and catalog forms. `shikigami-core/src/Shikigami/Capability/Mcp.hs` owns the public operator binding, approved tools, revision input and discovery comparison. `shikigami-core/local-host/Shikigami/Capability/Mcp/Local.hs` opens stdio sessions and constructs the provider. `shikigami-core/src/Shikigami/Execution/Tools.hs` owns durable tool selection and dispatch. Read the decision on binding identity, the current declared-tools authority contract and the existing implementation before extending them. [Binding revision](../adr/0065-mcp-provider-revisions-bind-the-approved-tool-contract.md) · [Declared-tool authority](../adr/0127-declared-tools-carry-their-authority-and-reach-each-host-through-one-decision.md)

## Plan of Work

**M1 — Verify the release handoff.** Require released connection/abort, per-request limits and checks, paged descriptors, descriptor-bound calls, opaque credential resolution and single-tool adaptation with structured results. Verify Hackage archives and matching tags, then build with the selected packages. Extend the operator binding with a remote variant and version its digest over endpoint identity, profile, limits and approved tool contracts. Keep credential values out of the digest, logs and declarations. A changed endpoint or approved schema must change the revision. Retain the codec and digest for existing stdio bindings. Show an old tools file still resolves and a remote binding with a credential-bearing URL is refused. Read the three producer contracts and the adapter before choosing bounds. [Client](mori://shinzui/baikai/plans/30-mcp-transport-and-json-rpc-client-core) · [Tools](mori://shinzui/baikai/plans/31-mcp-tool-discovery-and-invocation) · [Auth](mori://shinzui/baikai/plans/32-mcp-authentication-headers-tokens-and-oauth) · [Adapter](mori://shinzui/shikumi/plans/30-mcp-to-tool-adapter-surfacing-mcp-tools-into-the-registry)

**M2 — Exercise one protected endpoint.** Use the released Baikai library to open the remote branch and C5's single-tool adapter on the verified descriptor. Keep exact native/logical names, the operator's description and the existing `overlay__*` name. Before connect, every discovery request/page and each invocation, apply the appropriate current authority for this principal, binding revision and operation. Resolve the operator's token through the auth hook. Granting HTTP access cannot authorize a tool. Reject missing approved tools, duplicates and schema drift. Extra unapproved tools stay off the menu. Acquire a consistent descriptor set for each lease. Count total pages, descriptors and bytes, bound connect/discovery/call time, and abort on a deadline. Use the remote limits and fresh checks in the binding ADR and historical [plan 12](12-per-agent-mcp-server-declaration-in-agent-dhall.md) as acceptance fixtures. Release on denial, cancellation, partial acquisition and normal completion.

**M3 — Qualify the host.** Have the ordinary Skill menu expose one approved observation, call it by its logical name and place a structured result on the next model turn. Capture the native method/name/arguments at the HTTP fixture. Exercise one-off and durable Skill acquisitions. A saved accepted result must replay with the endpoint offline and no IO. Pending work can reacquire only its exact binding under fresh authority. Exercise the local stdio regression, an unsupported host, and an unapproved server/tool. Check that public action records report admission or refusal without disclosing credentials. Document operator setup and the supported host matrix beside the [declared tools guide](../user/declared-tools.md).

## Concrete Steps

From the Shikigami repository root, run the existing local and durable suites with the new fixtures registered:

```bash
nix develop --command cabal build all
nix develop --command cabal test shikigami-core:shikigami-core-test --test-show-details=direct
nix develop --command cabal test shikigami-core:shikigami-core-postgres-test --test-options='--num-threads=1'
```

If a durable body changes, follow [workflow versioning](../workflow-versioning.md) and run the repository's upgrade gate against the actual pre-change commit.

## Validation and Acceptance

Use a loopback modern server with two discovery pages and an observation returning structured JSON. A denied connect yields zero requests, a revoked second page yields one list request and zero calls, and a denied invoke yields zero tool calls. An approved invocation reaches the server once. Test expired credentials, unknown binding revision, input/output schema mismatch, oversize result, timeout and cancellation. Verify the server sees closed response streams, the model receives the correlated result, and the operator's sentinel secret never appears in records. Run against packaged dependencies, record the solve and prove an existing stdio binding still calls the same approved tool.

## Idempotence and Recovery

A failed discovery never publishes a partial menu. Preserve historical bindable revisions for pending runs and propagate uncertain calls to the execution owner. The host decides whether a new observation attempt is permitted. Replay an accepted result without acquiring the remote provider.

## Interfaces and Dependencies

This child owns the remote operator binding, provider construction and host qualification. Baikai owns MCP profiles, tokens, pagination and transport. Shikumi owns rich dynamic-tool adaptation. The common overlay registry owns final names and lease cleanup after successful acquisition. [Shipped local baseline](../capabilities/declared-tools.md)

Revision (2026-12-01, claude-opus-5-5). Recorded the implementation status of M1–M3 and the producer blockers FRIC-133 and FRIC-134. Recorded the remote-binding, credential-reference, observation-only and per-send authority decisions.

Revision (2026-12-01, claude-opus-5-5). Completed M1 with the released `baikai-mcp` 0.1.0.1 and M3 with the durable Skill replay, exact-binding and fresh-authority fixtures, a rejected-credential case and a live `mcp-server-git` stdio regression. Recorded the uncertain-denial and durable-model findings and the outcome.
