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
  reviews:
    - model: "gpt-6.2-sol"
      harness: "codex-cli"
      at: 2026-12-27T04:16:43Z
      verdict: "changes-requested"
      note: "Original draft relied on capture and retention behavior the current runtime does not provide."
  revisions:
    - model: "gpt-6.2-sol"
      harness: "codex-cli"
      at: 2026-12-27T04:21:46Z
      mode: "update"
      note: "Specified capture provenance, deterministic preview sizing, fresh page delivery authorization, and continuation recovery."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T04:27:44Z
      mode: "implement"
      note: "Implement protected result capture, continuation recovery and authorized delivery"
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

- [x] 2026-12-27 M1. UTF-8, escaping, capture loss and shared preview budget checks passed. The protected receipt also bounds unusually large escaped streams.
- [x] 2026-12-27 M2. The fixed-menu Skill read two pages through recreated executors with one real launch.
- [x] 2026-12-27 M3. Combined compaction and restart recovered the tail. The reader refused foreign, altered, revoked and expired cursors. Revocation after page commitment also blocked delivery.

## Surprises & Discoveries

`Workspace.Local.Launcher` decodes captured bytes leniently before `Declared.Local` assembles its
result. Invalid byte provenance and per-stream loss must be captured before the legacy JSON output
is built. The replay store retains accepted operation payloads and has no automatic deletion path.


The launcher permits four MiB per stream but protected receipts permit
one MiB. Two streams share a million encoded bytes, lending slack to each
other. The host ceiling remains unchanged and the preview reports the
additional irreversible loss in UTF-8 bytes where known.

## Decision Log

2026-12-26. Keep the original host capture ceiling. Introduce a smaller model preview and a protected
read of retained bytes. A continuation is a position within one immutable result. It confers no read
authority.

2026-12-27. Review update. Distinguish active page access from replay retention and keep its latest
continuation available when context compaction drops a tool message. Authorize each delivery against
the original source binding, including retries that have a retained page.


2026-12-27. Carry cursors in a typed continuation message that the store
replaces from the accepted checkpoint and following outcomes. Reserve
recent history independently of that message. Only the local declared CLI
adapter currently supplies an authorized capture lease. A workspace
artifact identifier by itself offers no such read port.

## Outcomes & Retrospective

The API model saw bounded observations while protected replay kept the
source result. The reader never reacquired the source lease to launch a
command. The [combined measurements](../evidence/tool-menu.md) include
the summary and both page reads. Local artifact listings report unknown
capture completeness and stay outside model context. Other owners must
supply a bounded authorized capture port before issuing cursors. No
friction entries were recorded for this child.


## Context and Orientation

`shikigami-core/local-host/Shikigami/Workspace/Local/Launcher.hs` bounds stdout and stderr before
decoding. `shikigami-core/local-host/Shikigami/Capability/Declared/Local.hs` exposes the decoded streams
and one combined truncation flag in its legacy JSON output.
`shikigami-core/src/Shikigami/Execution/Executor.hs` commits the rich result, and
`shikigami-core/src/Shikigami/Execution/Store.hs` rebuilds model observations from
`Transcript.observationBlocks`. The store rejects a group of required observations larger than the
context ceiling. `shikigami-agent/src/Shikigami/Agent/Command/Artifacts.hs` separately lists local files.
Those paths are host data.
[ADR 53](../adr/0053-execution-lifecycle-and-protected-replay-share-an-atomic-boundary.md) keeps full
replay bodies protected,
[ADR 127](../adr/0127-declared-tools-carry-their-authority-and-reach-each-host-through-one-decision.md)
bounds CLI calls and
[ADR 147](../adr/0147-a-gate-decides-by-declared-checks-and-asks-only-when-one-fails.md) requires
complete evidence for content checks. `shikigami-core/src/Shikigami/Workspace/Process.hs` already
distinguishes a captured stream's digest, size and truncation.
[ADR 150](../adr/0150-model-facing-tool-views-carry-no-authority.md) distinguishes result
presentation, source evidence and access authority.


## Plan of Work

### M1. The first preview describes exactly what can be read.

Add `shikigami-core/src/Shikigami/Execution/ResultPage.hs` with a versioned result reference scoped to
execution, accepted operation, stream, retained-content digest and retained length. A continuation
adds the next byte offset. Byte intervals are half-open UTF-8 offsets into retained stream content.
Measure the serialized model envelope separately so escaping and metadata count toward the request
budget. Carry source completeness, known dropped bytes, and an optional next cursor. A boolean-only
truncation flag means the amount discarded is unknown. Keep exit status, timeout, stdout, stderr and
errors distinct. A complete stream can have a shorter model preview. A fully paged stream can still
represent a partial capture.

Start with a declared CLI observation using the real launcher and a counting fixture. At the trusted
capture boundary preserve per-stream retained byte counts and loss information before lenient decode.
Page valid textual capture on UTF-8 boundaries. Expose only a bounded loss-marked preview for invalid
or unknown encodings, with no continuation for those streams. Distinguish a capture cut within a
multibyte character from malformed source text. The capture ceiling and protected payload limit still
apply. Preserve the normal launcher and declared-tool output for non-opted-in consumers.

Commit the protected result and its reference together through `Executor.hs` and `Store.hs` in
`shikigami-core/src/Shikigami/Execution/`. Derive the model projection from settled results in
`Store.modelReplayWindow` before checking the mandatory tool observation group. Start with 4096
serialized bytes per stream for preview text and reduce it deterministically for the group allowance.
Use the existing pinned model input allowance after reserving the menu and other mandatory input.
The initial fixture uses the fixed menu, and the combined path supplies the actual selected menu.
Charge all envelopes, errors, structured JSON and extension fields to the allowance. Render a pageable
stream only through its preview so another rendering path cannot expose its tail. Refuse before the
model send if even the minimum envelopes cannot fit. A fixture with a multibyte boundary, escaped
text, and multiple tool responses in one reply must fit and leave the retained tail out of model
context. Keep historical encodings byte-compatible. Provider text resembling a reference stays text.

### M2. The same execution can read subsequent pages after restart.

Add the opt-in `read_tool_result` helper via `shikigami-core/src/Shikigami/Execution/Tools.hs`. Extend
the existing harness setting in `shikigami-core/src/Shikigami/App/Config.hs` and freeze the reader
option in the execution's admitted policy. The model supplies one continuation. The helper uses
trusted execution coordinates to resolve a committed
source operation and approved stream before serving a bounded page. Check the execution owner,
active execution state, exact source capability and fresh read authority, stream identity, digest,
length and UTF-8 offset. Resolve the original action scope from protected invocation metadata and use
the authority port to check that scope without invoking the source tool. If an adapter cannot authorize
that read, it cannot issue a continuation. Enforce existing operation, turn, resource and payload
limits. Issue cursors from the previous page's end. Invalid, expired and unauthorized
continuations return the same bounded refusal. A retry reuses its accepted page bytes only after the
same fresh check. If authority changes between page commitment and its first model delivery, refuse
that delivery. Previously delivered history cannot be recalled. A page points into the same source
stream and creates no further pageable object.

Keep the latest outstanding continuation for the active result's streams in bounded execution-owned
context metadata. Rebuild it from committed operations and present it as a mandatory part of the next
ordinary request, including after compaction drops the source group. Opening a newer pageable result
replaces the automatically carried continuations. The reader still accepts an earlier cursor for an
authorized retained result in the same execution. Charge the rendered metadata against the request
budget. Never manufacture a continuation from summary text. Exercise this milestone in a fixed-menu
run stopped after one page commits. Resume and read the remaining text with one source launch.

Extend the common representation to retained textual tool results and existing workspace output
references where their owner offers bounded authorized reads. Adapters that discard output report
permanent truncation with no continuation for the lost suffix. For local playbook artifacts reuse the
same completeness vocabulary in listing and review. Keep raw host paths, secret-bearing metadata,
binary payloads and private files out of model requests. `Playbook.Run.toolFacts` and `Playbook.Gate`
continue to use full eligible owner evidence and reject incomplete streams for content checks.

### M3. The complete reader survives replay and enforces isolation.

Exercise the real durable Skill with a scripted model that requests two additional pages around a
restart. Use `shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs` and extend
`shikigami-core/test/Shikigami/DeclaredToolsSpec.hs`,
`shikigami-core/test/Shikigami/PlaybookGateSpec.hs` and
`shikigami-agent/test/Shikigami/Agent/ArtifactsSpec.hs`. Allow reads only while the execution is active
and close access permanently at terminal state. Keep the accepted source outcome and page receipts
under the existing replay owner, which retains operation evidence after execution ends. Verify that a
worker restart preserves access while its execution is active and a terminal execution refuses new
page reads with its replay result still available to the replay owner. Document supported providers,
limits and permanent loss in
[declared tools](../user/declared-tools.md).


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
cabal build exe:api-baseline exe:shikigami exe:shikigami-admin exe:shikigami-local exe:shikigami-machine-admin exe:shikigami-machine shikigami-core kikan-shikigami-binding
just cli-bin
just api-baseline
```

Use a fixture writing a known multibyte line over a page boundary and a sentinel near the tail of each
stream. Check one launcher invocation in the fixture's external counter before and after the page reads.
All named suites should pass.


## Validation and Acceptance

For valid retained text, concatenating the preview and subsequent pages must reproduce the exact
retained bytes, with no gap or overlap. Check the exact limit, a long single line, two streams, timeout,
invalid bytes and discarded suffix. Force compaction to drop the original tool message and verify the
model can still read the tail after restart. Cross-run, tampered, revoked and expired continuations
receive the same bounded refusal without result bytes. Include revocation after a page is committed
and before delivery. Reading every available page of a truncated result leaves the gate's
incomplete-evidence verdict unchanged. A crash after result commitment must never relaunch the command.


## Idempotence and Recovery

Use ephemeral test directories. Preserve retained objects on a failed page read. Never refill them by
invoking the original tool. If a new storage table is required, apply an additive migration twice in
scratch and verify old results with no reference still render normally. Disable new references before
retiring any reader.


## Interfaces and Dependencies

No hard prerequisite. Own the result-outcome encoding, protected access, observation projection and
reader. Register `read_tool_result` through the existing fixed menu first. Supply the counting fixture
and bounded preview projection for the combined regression.
[Plan 161](../plans/161-offer-relevant-tools-and-trusted-guidance-within-the-model-budget.md) owns menu
selection, input encoding and guidance. When both features are enabled the reader is a required helper
in every ordinary and repair menu. The preview and continuation projection remain the same input to
budgeting for either menu. Use the existing protected execution storage. Follow
[workflow versioning](../workflow-versioning.md) for changes under Agent or Flow. Declare a permanent
patch in `domain/shikigami` for changed step shapes, retain the old branch and
test a suspended pre-change journal alongside a fresh run. Preserve absent-field encoding and old result
readers. Apply
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
and [the baseline policy](../architecture/api-baseline.md) to reviewed surface changes. Run the
compatibility gates on the committed candidate with a clean core tree.
