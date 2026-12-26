---
id: 155
slug: record-denied-tool-calls-as-refused-before-dispatch
title: "Record denied tool calls as refused before dispatch"
kind: exec-plan
created_at: 2026-12-26T20:41:42Z
intention: "intention_01mat1c89getsbd3je3z49vb4y"
master_plan: "docs/masterplans/25-make-agent-outcomes-trustworthy-across-failures-and-restarts.md"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-26T20:41:42Z
---

# Record denied tool calls as refused before dispatch

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Revoking a tool grant should end a pending durable Skill call promptly. An operator should see a
refusal, zero sends and no reconciliation task for that call. A lost response after a send must still
protect the potentially completed effect.


## Progress

- [ ] M1. A denied invocation settles once with zero tool calls.
- [ ] M2. Recovery preserves unknown effects and prior reservations.


## Surprises & Discoveries


## Decision Log

2026-12-26. Classify by positive evidence from the invocation guard. Provider error text, a general
validation failure and elapsed time cannot prove that nothing ran.


## Outcomes & Retrospective


## Context and Orientation

A Skill runs a model and its requested tools. An overlay adds tools supplied by a leased provider. In
`shikigami-core/src/Shikigami/Capability/Provider.hs`, `guardCapabilityTool` wraps both typed and
dynamic tools. A denied policy currently throws a validation error. In
`shikigami-core/src/Shikigami/Execution/Executor.hs`, `dispatchTool` treats errors escaping the tool
interpreter as unknown. `shikigami-core/src/Shikigami/Execution/Driver.hs` then permits bounded recovery
for a repeatable observation. The revoked-grant case in
`shikigami-core/test-postgres/Shikigami/RemoteMcpWorkflowSpec.hs` currently accepts an unresolved
execution. See
[Plan 142](../plans/142-run-approved-remote-mcp-tools-through-the-existing-declared-tool-provider.md)
and [declared tools](../user/declared-tools.md).

[ADR 36](../adr/0036-external-agent-actions-require-fresh-exact-authorization.md) requires fresh
authorization of the exact operation.
[ADR 54](../adr/0054-execution-attempts-own-dispatch-fences-and-generation-wakes.md) makes the dispatch
lease the exclusive right to attempt work. The lease may already be marked started when this guard runs.
[ADR 60](../adr/0060-safe-recovery-spends-new-attempts-and-retains-independent-receipts.md) preserves
independent reservations for earlier uncertain attempts.


## Plan of Work

### M1. A denied invocation settles once with zero tool calls.

First tighten the revoked-invoke case while still allowing discovery. Count the exact invocation
decision separately from connection checks. Require one denial, no tools/call request, one committed
`OperationDenied`, terminal failure and no recovery job. Observe the old test fail on the unresolved
state.

Give the durable adapter in `shikigami-core/src/Shikigami/Execution/Tools.hs` a per-invocation typed
result from the final authorization guard. One implementation is a private single-use witness captured
by the wrapper for the requested leased tool and read by the executor only on interpreter failure. Bind
it to the current attempt and tool. Only a definitive policy denial before entering the body can set it.
Preserve the existing failure behavior for callers outside durable execution. Keep the guard immediately
adjacent to invocation. Route the proven refusal through the existing `denied` commit and `WorkFinished`
continuation.

### M2. Recovery preserves unknown effects and prior reservations.

Extend `shikigami-core/test/Shikigami/CapabilityProviderSpec.hs` for both tool representations and
`shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs` for duplicate deliveries, a stale
lease and a late receipt. Inject the same error from inside a body after incrementing a send counter.
Its outcome must stay uncertain. Test a transport that loses its response and a tool returning an
ordinary model-visible error separately. Keep cleanup failure from overwriting an accepted commit.
Update the denial paragraph in [declared tools](../user/declared-tools.md).


## Concrete Steps

From the repository root, initialize the schema if empty and enter the development shell. Run the
relevant suite after each milestone and all suites below for acceptance. Register new test modules in
their suite’s Cabal stanza and Main module. The PostgreSQL suite uses `withShikigamiMigratedSuite` in
`shikigami-migrations/test-support/Shikigami/Migrations/TestSupport.hs` for an isolated database per
example. Use the test fixture and disposable inputs throughout.

```bash
git submodule update --init
nix develop
cabal test shikigami-core-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-core-postgres-test --test-show-details=direct --test-options='--num-threads=1'
just kernel-fitness
just keiro-gate api-baseline-v1
just api-baseline
```

Look for the revoked-grant case in the PostgreSQL output and require both suites to pass. Use the
loopback fixture with a sentinel credential. No real MCP server or model key is required.


## Validation and Acceptance

Replay after the committed denial with the server offline. Require identical refusal, no new decision,
no provider acquisition and no outstanding reservation for this refused attempt. An older genuinely
unknown attempt remains held until its own receipt arrives. An allowed invocation still reaches the
server once. Check the public detail and action record for a bounded refusal with no credentials or
invocation payload.


## Idempotence and Recovery

Recreate the fixture per case. Never rewrite historical unresolved attempts as denials. On a crash
between the decision and its durable commit, retain ordinary fenced recovery unless durable proof
exists. A later denial cannot settle a previous unknown send.


## Interfaces and Dependencies

No hard prerequisite. `shikigami-core/src/Shikigami/Execution/Transcript.hs` owns `OperationDenied` and
`shikigami-core/src/Shikigami/Execution/Store.hs` owns attempt settlement and wake publication. Keep the
new evidence internal to Shikigami. Reuse the tool interface from
`mori://shinzui/shikumi/packages/shikumi-tools`. No new public exception convention is needed. Follow
[workflow versioning](../workflow-versioning.md) for changes under Agent or Flow. Declare a permanent
patch in `domain/shikigami` for changed step shapes, retain the old branch and test a suspended
pre-change journal alongside a fresh run. Preserve absent-field encoding and old result readers. Apply
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
and [the baseline policy](../architecture/api-baseline.md) to reviewed surface changes. Run the
compatibility gates on the committed candidate with a clean core tree.
