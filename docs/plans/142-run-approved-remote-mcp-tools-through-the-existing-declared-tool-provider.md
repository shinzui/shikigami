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
---

# Run approved remote MCP tools through the existing declared tool provider

## Purpose / Big Picture

An agent declaring `McpTools { server = "echo", tools = ["echo"] }` can call the operator's remote HTTPS observation tool during a Skill run and receive its result. The operator chooses the endpoint, transport profile and credential reference in the tools catalog. Agents use the existing declaration syntax. The representative proof is a local protected HTTP fixture, a scripted model, and a recorded admitted or refused action.

## Progress

- [ ] M1. Shikigami solves against released producers and its operator catalog can distinguish remote and stdio bindings.
- [ ] M2. Authorized discovery and invocation run through a bounded remote lease and preserve approved descriptors and results.
- [ ] M3. One-off and durable Skill fixtures prove admission, failure, cleanup and recovery through the ordinary execution path.

## Surprises & Discoveries

[Plan 128](128-let-agents-declare-cli-tools-and-mcp-servers-with-authority-attached-to-the-declaration.md) already delivered declaration, grant, local stdio discovery and tool dispatch. The narrow local session returns raw JSON and discovery currently holds the native name and input schema. Check the released adapter against the richer output, output-schema and cancellation requirements before binding it to that interface.

## Decision Log

- **2026-11-30.** Use the existing declared-tools provider and operator catalog. Keep local stdio available. The active host scope here is remote observations in the Skill overlay path. Vendor-managed coding-agent launches and durable CLI step execution have their own transport and admission rules. Unsupported remote bindings in other hosts must receive an explicit refusal.

## Outcomes & Retrospective

Not started. The released Baikai client, authentication API and Shikumi adapter are hard prerequisites. The existing stdio run is a regression fixture.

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
