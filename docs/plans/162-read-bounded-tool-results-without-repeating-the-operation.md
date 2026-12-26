---
id: 162
slug: read-bounded-tool-results-without-repeating-the-operation
title: "Read bounded tool results without repeating the operation"
kind: exec-plan
created_at: 2026-12-26T20:41:42Z
intention: "intention_01mat1cma1ent9vam2sxk75wpe"
master_plan: "docs/masterplans/27-make-governed-tools-easier-for-agents-to-use.md"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-26T20:41:42Z
---

# Read bounded tool results without repeating the operation

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

When a build log exceeds the model's preview, the agent can retrieve the next retained portion without
running the build again. It can distinguish unread retained text from bytes discarded at capture. An
incomplete log cannot pass a completeness-dependent gate.


## Progress

- [ ] M1. The first preview describes exactly what can be read.
- [ ] M2. The same execution can read subsequent pages after restart.
- [ ] M3. The complete reader survives replay and enforces isolation.


## Surprises & Discoveries


## Decision Log

2026-12-26. Keep the original host capture ceiling. Introduce a smaller model preview and a protected
read of retained bytes. A continuation is a position within one immutable result. It confers no read
authority.


## Outcomes & Retrospective


## Context and Orientation

`shikigami-core/local-host/Shikigami/Capability/Declared/Local.hs` returns captured stdout, stderr and a
truncation flag. `shikigami-core/src/Shikigami/Execution/Transcript.hs` stores a rich tool response.
`shikigami-core/src/Shikigami/Execution/Store.hs` refuses mandatory observations that exceed the context
ceiling. `shikigami-agent/src/Shikigami/Agent/Command/Artifacts.hs` separately lists local files. Those
paths are host data.
[ADR 53](../adr/0053-execution-lifecycle-and-protected-replay-share-an-atomic-boundary.md) keeps full
replay bodies protected,
[ADR 127](../adr/0127-declared-tools-carry-their-authority-and-reach-each-host-through-one-decision.md)
bounds CLI calls and
[ADR 147](../adr/0147-a-gate-decides-by-declared-checks-and-asks-only-when-one-fails.md) requires
complete evidence for content checks. `shikigami-core/src/Shikigami/Workspace/Process.hs` already
distinguishes a captured stream's digest, size and truncation.


## Plan of Work

### M1. The first preview describes exactly what can be read.

Add `shikigami-core/src/Shikigami/Execution/ResultPage.hs` with a versioned result reference scoped to
execution, operation, stream, digest and retained length. Define a page with bounded text, actual
encoded byte interval, retained bytes, source completeness, known dropped bytes when reported and an
optional next cursor. Report unknown original length when a provider supplies only a boolean. Split on
valid UTF-8 boundaries and explicitly label invalid or lossy input. Keep exit, timeout, stderr and error
information separate. Set an initial preview target of 4096 encoded bytes per stream, narrowed by the
remaining request allowance. Fail explicitly when the minimum envelope cannot fit.

Start with a CLI observation using the real launcher and a counting fixture. In
`shikigami-core/src/Shikigami/Execution/Executor.hs` capture a trusted result before producing the
compact view. Keep retained content under the original output and protected storage limits. Bind the
page descriptor and protected result to the same accepted operation transaction in
`shikigami-core/src/Shikigami/Execution/Store.hs`. Carry only the preview into ordinary model context.
`observationBlocks` in `shikigami-core/src/Shikigami/Execution/Transcript.hs` also renders structured
and extension fields. Apply the same bound to the combined representation and ensure no duplicate field
reintroduces hidden content. Keep historical encodings unchanged. A provider-supplied string that
resembles a reference is ordinary data.

### M2. The same execution can read subsequent pages after restart.

Add an opt-in read-only helper via `shikigami-core/src/Shikigami/Execution/Tools.hs`. Restrict it to an
admitted execution, exact original capability and approved stream. Require fresh read authority, owner
identity, active retention, valid offset, digest and size. Enforce the normal operation, tool-turn and
resource limits. Issue cursors from the previous end position. Invalid cursors and expired data return
bounded errors, never a fallback shell command. A retry of the same accepted read reuses its protected
answer. Do not create a new pageable artifact for a page response.

Extend the common representation to retained textual tool results and the existing workspace output
references where the owner offers bounded authorized reads. For an adapter with only discarded output
return explicit permanent truncation with no fabricated continuation. For local playbook artifacts reuse
the same completeness vocabulary in listing and review. Keep raw host paths, secret-bearing metadata,
binary payloads and private files out of model requests. Preserve the full eligible gate input and the
existing refusal to infer absence from a cut stream.

### M3. The complete reader survives replay and enforces isolation.

Exercise the real durable Skill with a scripted model that requests two additional pages around a
restart. Use `shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs` and extend
`shikigami-core/test/Shikigami/DeclaredToolsSpec.hs`,
`shikigami-core/test/Shikigami/PlaybookGateSpec.hs` and
`shikigami-agent/test/Shikigami/Agent/ArtifactsSpec.hs`. Expire page access alongside the existing
replay retention policy after active use ends. Verify cleanup cannot remove a live result. Document
supported providers, limits and permanent loss in [declared tools](../user/declared-tools.md).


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
cabal test shikigami-agent-test --test-show-details=direct --test-options='--num-threads=1'
just kernel-fitness
just keiro-gate api-baseline-v1
just api-baseline
```

Use a fixture writing a known multibyte line over a page boundary and a sentinel near the tail of each
stream. Check one launcher invocation in the fixture's external counter before and after the page reads.
All named suites should pass.


## Validation and Acceptance

For valid retained text, concatenating the preview and subsequent pages must reproduce the exact
retained bytes, with no gap or overlap. Check the exact limit, a long single line, two streams, timeout,
invalid bytes and discarded suffix. Reject a cursor from another execution, changed digest, revoked
grant and expired payload without revealing existence or data. Reading every available page of a
truncated result must leave the gate's incomplete-evidence verdict unchanged. A crash after result
commitment must never relaunch the command.


## Idempotence and Recovery

Use ephemeral test directories. Preserve retained objects on a failed page read. Never refill them by
invoking the original tool. If a new storage table is required, apply an additive migration twice in
scratch and verify old results with no reference still render normally. Disable new references before
retiring any reader.


## Interfaces and Dependencies

No hard prerequisite. Own the result envelope, protected retention and reader here. Register through the
existing fixed menu first.
[Plan 161](../plans/161-offer-relevant-tools-and-trusted-guidance-within-the-model-budget.md) owns menu
selection and guidance when enabled. Do not add implicit tool access or a second artifact store outside
existing protection. Follow [workflow versioning](../workflow-versioning.md) for changes under Agent or
Flow. Declare a permanent patch in `domain/shikigami` for changed step shapes, retain the old branch and
test a suspended pre-change journal alongside a fresh run. Preserve absent-field encoding and old result
readers. Apply
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
and [the baseline policy](../architecture/api-baseline.md) to reviewed surface changes. Run the
compatibility gates on the committed candidate with a clean core tree.
