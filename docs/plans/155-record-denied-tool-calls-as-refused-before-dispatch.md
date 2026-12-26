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
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T21:20:25Z
      verdict: "changes-requested"
      note: "Check denial evidence before handling both escaped errors and recovered ToolRunFailed results. Exercise typed tools and both dynamic policies through the executor."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T21:26:53Z
      mode: "update"
      note: "Cover propagated and recovered guard errors with attempt-scoped denial evidence and controls after body entry."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T21:32:58Z
      mode: "implement"
      note: "Verify final authorization refusals and preserve independent attempt accounting."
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

- [x] M1 (2026-12-26). The tightened revoked-grant case first parked unresolved, then passed with one committed refusal, no send and offline replay.
- [x] M2 (2026-12-26). The real executor covered both dynamic policies and typed tools, and a superseded sender settled independently after a refused replacement.


## Surprises & Discoveries

The pinned tool interpreter can recover a guard's validation error as an ordinary tool
failure. The remote fixture exercises only the escaping error path.

The original remote fixture had no resource root. Enrolling a root made it possible
to check the actual settlement. The generic tool path retained unknown invoice cost
even for a proven refusal, so both direct and late settlement now distinguish denials.


## Decision Log

2026-12-26. Classify by positive evidence from the invocation guard. Provider error text, a general
validation failure and elapsed time cannot prove that nothing ran.


## Outcomes & Retrospective

The 979 core and 585 PostgreSQL tests passed. The 14 focused cases passed again
with lease cleanup failures after body entry. Kernel fitness, the Keiro gate
against api-baseline-v1 and the API baseline passed on the committed candidate.
ADR 54 records the distinction between a started lease and entry to a tool.
FRIC-157 in docs/friction-log/ was resolved by refreshing stale current-schema
fixtures without changing historical imports.


## Context and Orientation

A Skill runs a model and its requested tools. An overlay adds tools supplied by a leased provider. In
`shikigami-core/src/Shikigami/Capability/Provider.hs`, `guardCapabilityTool` wraps both typed and
dynamic tools. A denied policy currently throws a validation error. In
`shikigami-core/src/Shikigami/Execution/Executor.hs`, `dispatchTool` treats errors escaping the tool
interpreter as unknown. In `mori://shinzui/shikumi/packages/shikumi-tools`,
`runErasedOutput` in package-relative `src/Shikumi/Tool.hs` propagates thrown errors for
`PropagateErrors`. Typed tools and dynamic tools using `ObserveRecoverableErrors` convert
`ValidationFailure` into `ToolRunFailed`. The executor currently commits that inner error
as a model-visible observation and can continue. For an unknown effect,
`shikigami-core/src/Shikigami/Execution/Driver.hs` permits bounded recovery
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
result from the final authorization guard. Use a private single-use witness captured by the
guard for the requested leased tool. Bind it to operation, actual attempt, claim generation
and tool, and discard it with the callback. Only a definitive policy denial before entering
the body can set it. Read it immediately after `runErasedOutput`, before classifying either
an escaping error or a returned tool error. Never infer a denial from the error constructor
or text. Without the witness preserve both the unknown-effect path for escaping errors and
the observation path for ordinary returned errors. Propagate asynchronous interruption.
Preserve the existing failure behavior for callers outside durable execution. Keep the guard immediately
adjacent to invocation. Route the proven refusal through the existing `denied` commit and `WorkFinished`
continuation.

### M2. Recovery preserves unknown effects and prior reservations.

Drive a typed tool and both dynamic error policies through the real durable executor. Give
each valid arguments and a denied invocation. Require one refusal, zero body entries, no
subsequent model turn and no retry for all three. Repeat with an allowed invocation and
require one body entry. Exercise overlapping calls so a refusal cannot cross attempts.
Extend `shikigami-core/test/Shikigami/CapabilityProviderSpec.hs` for guard isolation and
`shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs` for duplicate deliveries, a stale
lease and a late receipt. After incrementing a send counter, throw the same validation error
inside each body. The propagating case stays uncertain and the two recovered errors remain
model-visible. None can commit a refusal. Separately lose a transport response and verify
the original hold, then return an ordinary tool error and verify the normal continuation.
Keep cleanup failure from overwriting an accepted commit or converting uncertainty into denial.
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

Revision (2026-12-26). Extended the denial proof to both interpreter error paths so recovered
errors cannot conceal a refusal or manufacture one after a send.
