---
id: 165
slug: watch-a-bounded-run-graph-through-shared-streamly-updates
title: "Watch a bounded run graph through shared Streamly updates"
kind: exec-plan
created_at: 2026-12-26T21:25:26Z
intention: "intention_01mat3wywqe16btdr1h4vwze1e"
master_plan: "docs/masterplans/29-subscribe-to-live-agent-task-graphs.md"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-26T21:25:26Z
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T15:24:06Z
      verdict: "changes-requested"
      note: "Correct the graph bounds, summary wait representation and approval fixture. Prevent stale actions on reattach and terminal races."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T15:28:34Z
      mode: "update"
      note: "Use the delivered three-node path and real approval and summary fixtures. Specify fresh joins, action expiry and terminal delivery."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T16:14:09Z
      mode: "implement"
      note: "Project bounded paths, share serial refreshes and verify the local watch against parked approvals."
---

# Watch a bounded run graph through shared Streamly updates

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Run `shikigami local runs watch RUN-ID` to see the current dependency graph and changes until a run
finishes or the viewer leaves. With `--json` each line is a complete machine-readable frame. A later
network adapter can use the same subscription without importing the CLI.


## Progress

- [x] 2026-12-27 UTC. M1. An authorized snapshot and a sequence of changes reconstruct the same bounded graph.
- [x] 2026-12-27 UTC. M2. Two viewers converge through one bounded Streamly producer even with missing wakes.
- [x] 2026-12-27 UTC. M3. The local command prints a snapshot, changes and a final status and exits cleanly.


The projection, registry and local executable are in place. Focused PostgreSQL checks
passed for the parked approval, nested Skill deadline and summary Join. The manual trial
observed a full pending snapshot, an action-free partial update before resume, then
a stale notice during resume and a successful replacement. Both serial PostgreSQL runs passed 640 cases each.
The final core and agent
runs passed 999 and 127 tests. User docs, kernel fitness, Keiro against `api-baseline-v1`
and all 24 API baseline surfaces passed with the additive pins in 75331717.

## Surprises & Discoveries

The two-reader approval check lives in `AgentWorkflowSpec.hs`. The metadata result omits the
local action but retains the review id in the approval key. The summary fixture in
`ExecutionTranscriptSpec.hs` reports a reason and deadline on the execution itself.


## Decision Log

2026-12-26. Use a serial Streamly producer per distinct authorized view. Share the resulting changes
through bounded subscriptions. A durable owner read is the source of truth. Wakes reduce latency and
periodic checks repair missed notifications.

2026-12-27. Use the existing foreground path unchanged. Give an attaching viewer the next
successful shared observation so a missed wake cannot replay an expired action from cache.


2026-12-27. Bind the store, reader, display policy and options when opening the registry.
The run id is the only key a subscriber can supply. A sink prepares its bounded output
under the read deadline and returns a nonblocking transaction for publication. The local
queue checks the last displayed action deadline even while waiting on the next read.

## Outcomes & Retrospective

The command and standalone executable recovered the same live wait and final lifecycle.
Stopping a viewer preserved the pending action. A missing run produced a diagnostic and
no JSON. The inspection host can now supply a single queue and read budget to this registry.
The idle CLI fixture passed on retry. When it stalled under Plan 166 as well,
FRIC-162 in `docs/friction-log/` was promoted to [IR-33](../improvement-requests/bound-idle-cli-session-cleanup.md).


## Context and Orientation

[Plan 159](../plans/159-explain-which-dependency-is-holding-an-agent-run.md) M2 passed. Begin here.
`shikigami-core/src/Shikigami/AgentRun/Explanation.hs` exports `explainRun`. It looks up admission
in `shikigami-core/src/Shikigami/AgentRun/Index.hs` and uses `gatherAdmittedRunFacts` and
`classifyRun` in `shikigami-core/src/Shikigami/AgentRun/Status.hs`. Pass the store, workflow id,
clock and optional local evidence reader. A successful `Explanation` contains lifecycle, root key,
observation time, coverage, sorted nodes and directed edges from each waiter to its dependency.
A generation distinguishes successive instances of one workflow. Missing admission or an
unretained instance cannot yield a graph.

The owner already checks approval and execution evidence through
`shikigami-core/src/Shikigami/Approval/Observation.hs` and
`shikigami-core/src/Shikigami/Execution/Observation.hs`. Follow
[ADR 149](../adr/0149-operator-reads-follow-owner-evidence-and-visibility.md) for current waits,
[ADR 151](../adr/0151-summary-settlement-and-context-adoption-are-separate-decisions.md) for
summary joins and [proposed ADR 152](../adr/0152-live-run-graphs-share-only-authorized-observations.md)
for visibility and recovery.

[ADR 21](../adr/0021-operator-verbs-wrap-the-owning-library.md) and
`mori://shinzui/keiro/okf/adrs/concepts/ADR-28` require supported owner reads.
[ADR 49](../adr/0049-public-run-status-composes-owner-reads-and-admission-receipts.md) defines lifecycle
precedence. Avoid the reconciliation write described by
[ADR 50](../adr/0050-run-status-reconciles-retained-dead-letters-through-the-released-read-api.md).
[ADR 30](../adr/0030-an-approval-request-is-a-durable-child-workflow.md) keeps review tokens private.
[ADR 71](../adr/0071-first-release-inspection-is-an-isolated-administrative-runtime.md) restricts
administrative display to metadata and isolates transport.
[ADR 145](../adr/0145-one-front-door-routes-planes-and-each-plane-keeps-its-executable.md) and
[ADR 146](../adr/0146-shell-completion-is-offline-bounded-and-routed-through-the-front-door.md) place
the command and its offline completion in the local plane.
`shikigami-core/src/Shikigami/Execution/SelectionRuntime.hs` already uses Streamly for model events.
Keep this stream independent of model execution.


## Plan of Work

### M1. An authorized snapshot and a sequence of changes reconstruct the same bounded graph.

Create `shikigami-core/src/Shikigami/AgentRun/TaskGraph.hs`. Register it in the
`internal` library of `shikigami-core/shikigami-core.cabal`. Project the explanation without
another traversal. Keep its run, optional execution and optional approval, at most three nodes
and two edges. The 100 child rows across pages and 256 approval associations are owner read
limits. Preserve reasons such as unknown wait or unresolved effect, state and optional deadline.
Never manufacture an operation, timer or summary node. Include an edge only with both endpoints.

Use two trusted policies. For local output preserve `Key` (owner, identifier, generation) and
only the owner's current `InspectReview` action on complete coverage before its deadline.
For inspection omit the inbox reader by passing `Nothing`. Allow only the requested
root, lifecycle, coverage, observation time, owner kinds, generations, safe states, reasons and
deadlines. Replace each visible child identity in nodes and edges with the same opaque reference.
Allocate references per view, keep them stable for unchanged keys and never reuse a retired
reference in that stream. Keep a private mapping only for live keys. Filter before counts, caching and
change detection. Exclude local hints, raw child ids, paths, tokens, prompts and raw failures
even from errors. Never use the explanation's generic JSON as the administrative response.

Start with a snapshot containing a stream instance, sequence and graph. An update carries the
same instance, exact base sequence, next sequence, changed metadata and sorted node and edge
removals and upserts. Apply all edits together. Reject gaps or a different instance. Ignore
`observedAt` alone for change detection but refresh it for new snapshots. Replace the graph on
root generation change, lost continuity or ambiguous removals under `Partial` coverage.
A missing node cannot establish completion. Treat `Stale` as invalidated evidence even if the
earlier lifecycle looks terminal. Only a fresh owner verdict of `Succeeded`, `Failed` or
`Cancelled` ends the watch.

Provide one pure reducer in the graph module. In
`shikigami-core/test/Shikigami/AgentRun/TaskGraphSpec.hs` apply the frames with that reducer
and compare its result with the next projection. Exercise simultaneous removals and
additions, cycles and missing endpoints as invalid input, generation changes, hidden branches,
equal timestamps with different states, clock-only refreshes and stale terminal reads.

Use the “approved answer resumes and dispatches sink once” case in
`shikigami-core/test-postgres/Shikigami/AgentWorkflowSpec.hs`. Compare projections under its
fixed clock and counted inbox reader. Assert zero additional inbox reads for metadata and
scan the entire administrative encoding for the review id and captured token. Keep usage queries
out of both paths. Retain failure cases in `shikigami-core/test-postgres/Shikigami/AgentRun/IndexSpec.hs`.
Exercise the full three-node path and the earlier permission deadline in
`shikigami-core/test-postgres/Shikigami/ExecutionSelectionWorkflowSpec.hs` using its local inbox.
In `shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs` use the held-provider
`Join` fixture from [Plan 164](../plans/164-run-speculative-summaries-alongside-foreground-skill-work.md).
Require the execution reason “waiting for background summary” and its deadline only while the
current generation has a confirmed foreground wait. Check release or rotation clears old evidence.

### M2. Two viewers converge through one bounded Streamly producer even with missing wakes.

In `shikigami-core/src/Shikigami/AgentRun/Watch.hs` accept a scoped reader, validated limits, clock and
wake source. Use `Streamly.Data.Stream.unfoldrM` for serialized refresh steps and
`Stream.fold Fold.drain` over `Stream.mapM` for publication, from
`mori://composewell/streamly/packages/streamly-core`. Put acquisition and teardown outside the stream in
a bracket. Declare direct `async` and `stm` dependencies in the `internal`
library of `shikigami-core/shikigami-core.cabal`, which already depends on `streamly-core`.
Register the watch module there. Declare test dependencies where used. Keep WAI, WebSockets
and inspection packages out of the domain library.

Scope a registry to one host and store. Key it by exact run id, trusted visibility scope,
local evidence source and view options. Cap active views, subscribers, concurrent reads, read
duration, frames and bytes. Include initializing and retiring workers in capacity. Use one
supervised worker per key. In STM (Haskell's transactional memory), register each subscriber
before sampling. Batch simultaneous joins into one read. For a join during a read schedule
the next permitted refresh. Give pending viewers a full snapshot even when existing viewers
need no update. Commit the visible cache and nonblocking offers together. Never enqueue a
delta first. On overflow clear obsolete frames, flag resynchronization independently of queue
space and stop deltas until a new snapshot. Let a host supply the bounded offer so a socket
can charge all its subscriptions to one queue.

Pass the entire refresh through the host's read budget, including projection, comparison
and bounded frame preparation. Keep network writes outside. For the single local viewer start with
one read at a time, a one-second fallback, a five-second read deadline, 16 frames, 256 KiB
per frame and 512 KiB total queued bytes. Validate injected limits. Keep a deadline on local
hints even during a delayed read. Invalidate expired actions before delivery and request a
fresh observation. A stalled viewer cannot delay a healthy viewer.

While at least one view exists, have one scoped pump call `Keiro.Wake.wakeSignalFromStore` and
`waitForWake` in `mori://shinzui/keiro/packages/keiro`. The wait consumes notifications on its cursor.
Advance one shared counter when notifications arrive. Sample it before reading and retain changes during
the read for the next allowed refresh. Throttle bursts, never overlap reads for one key and refresh on a
finite fallback timer even when the counter is unchanged. Missed notifications and time-based deadlines
must both converge. On initial failure return a typed refusal without an empty graph.
After publication, `Unavailable`, a timeout or `Stale` clears actions, purges queued changes
and suspends deltas. A stale notice tells the viewer to discard the prior action immediately.
Coalesce stale notices and retry at a bounded cadence. Resume with a snapshot even if the
graph is unchanged. Report `MissingAdmission`, `NotRetained` and `InvalidHistory` distinctly
and stop. Propagate asynchronous cancellation. Retire the worker after offering the final
state, leaving it available to drain before end-of-stream. A late join must get its own
confirmed snapshot or a retryable refusal.

Extend `shikigami-core/test-postgres/Shikigami/AgentWorkflowSpec.hs` with two subscribers to a suspended
approval. Resolve it through its owner while the test evidence reader still matches. Suppress notifications with
`Keiro.Wake.neverWake` and drive the refresh clock. Both views must remove the action on the next
successful poll. Count reads, test a wake during sampling, force one queue to overflow, and join all
workers on last detach, terminal delivery or cancellation. Ensure a simultaneous new attach cannot
inherit a retiring worker. Test reconnect while a peer stays subscribed, failure followed by
unchanged recovery, expiry without a notification, overflow at completion and a terminal first read.

### M3. The local command prints a snapshot, changes and a final status and exits cleanly.

Re-export only the modules needed by the local adapter through the main core library. Extend `runsParser` in
`shikigami-agent/src/Shikigami/Agent/Command.hs` before the positional fallback, and `RunsQuery` and
`runLocalRuns` in `shikigami-agent/src/Shikigami/Agent/Command/LocalRuns.hs`.
Validate natural and UUID run ids with
`Keiro.Workflow.Types.mkWorkflowId` as used by `shikigami-core/src/Shikigami/Agent/RunJob.hs`.
Follow `ExplainRun` for migration verification and inbox selection. Keep `withStore` open
through the subscription and teardown. Give watch its own JSON help for streaming output.
Render the first graph and meaningful state changes in text. Flush one versioned
JSON object per line in JSON mode, diagnostics on stderr. On overflow announce resync and attach for a
new snapshot. Emit the final state before closing. Exit successfully for a delivered terminal verdict,
including failed or cancelled runs. Report watch failures on stderr with a nonzero exit.
Interrupt or a broken pipe releases only the subscription.

Update `localVerbs` in `api-baseline/surfaces.dhall`, [local operator usage](../user/local-operator.md)
and the tests in `shikigami-agent/test/Shikigami/Agent/CommandSpec.hs` and
`shikigami-agent/test/Shikigami/Agent/FrontDoorSpec.hs`. Check both entry points, offline verb completion
without run id lookup, existing explain, usage and positional detail, malformed ids and mixed
flags. Document snapshot replacement, sequence gaps, terminal handling and the visibility
key in the local guide and record the evidence in ADR 152.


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
cabal build exe:api-baseline exe:shikigami exe:shikigami-admin exe:shikigami-local exe:shikigami-machine-admin exe:shikigami-machine shikigami-core kikan-shikigami-binding exe:shikigami-migrate
just cli-bin
just user-docs-validate
just kernel-fitness
just keiro-gate api-baseline-v1
just api-baseline
```

Run both core suites for M1 and M2, then all three for M3. Expect `PASS` from each suite.
Inspect the baseline diff. For the intended additive changes only, refresh the local help and, if new modules
are re-exported, core exposure. Review the resulting goldens and rerun the gate.

```bash
just api-baseline-pin cli-shikigami-local
just api-baseline-pin core-exposed-modules
git diff -- api-baseline
just api-baseline
```

For a manual check use the [Plan 159 disposable trial](159-explain-which-dependency-is-holding-an-agent-run.md#concrete-steps)
through the first parked run. Keep that Bash shell open. Set RUN_ID and REVIEW_ID from its
output. In the same shell start the viewer and wait until the first line shows the pending
action before resolving that review.

```bash
shikigami local runs watch "$RUN_ID" --json > "$trial/watch.jsonl" &
watch_pid=$!
echo "$watch_pid" > "$trial/watch.pid"
head -1 "$trial/watch.jsonl"
```

If the first line has not arrived, repeat the last command. After resolving, check that the
action disappears before running the resume command.

```bash
shikigami local approvals resolve "$REVIEW_ID"
tail -2 "$trial/watch.jsonl"
```

Once the viewer has withdrawn the hint, resume that run and wait for the viewer to exit.

```bash
shikigami agent run --set trust.tier=local-operator --set approval.require_outputs=local.report \
  --agent agents/proof/portable-note.dhall --resume "$RUN_ID"
wait "$watch_pid"
cat "$trial/watch.jsonl"
```

If interrupted, stop only this shell's still-running watch job before exiting the trial shell.
Expect a snapshot first and a confirmed terminal state last. Exit the shell to stop its database. Apply
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
and [the baseline policy](../architecture/api-baseline.md) to the exported interface and verb. Run the
gates against the clean committed candidate.


## Validation and Acceptance

Register two identical subscribers before releasing the first sample in a controlled test.
Observe one initial read and at most one in flight per key. A different authority must
use a separate view. A burst during a read causes a bounded follow-up, an
unchanged poll emits no delta and a lost wake converges on the first successful fallback
read. Under saturation expect stale status and bounded retry. Replay the output using the reducer
and compare with a fresh projection under the same scope. Ignore observation time and relabel
opaque child references by dependency path only when comparing independent views.
Verify slow-subscriber recovery, no private data in any frame, zero reads after last release and
unchanged durable state from observation alone.


## Idempotence and Recovery

The watch has no persistent cursor. Discard a stale instance or sequence gap and request a fresh
snapshot. On shutdown cancel and join the reader and wake pump before releasing the store. Repeat
fixture tests with a fresh database. Reverting the command and producer requires no journal or schema
change.


## Interfaces and Dependencies

EP-1 consumes the accepted bounded read and local evidence rules of
[Plan 159](../plans/159-explain-which-dependency-is-holding-an-agent-run.md) through M2. Offer a scoped
subscription, next-frame read and safe release with opaque trusted scope and a pure snapshot projection.
[Plan 166](../plans/166-serve-live-task-graphs-on-the-authenticated-inspection-listener.md) supplies the
administrative read budget and delivery limits. Pass the read operation into the producer so the same
algorithm works in both environments. No dependency on the server or inspection runtime belongs in the
local executable.

2026-12-27 revision. Matched the delivered explanation and its fixtures. Added scoped child
references and fresh join, expiry and recovery checks to prevent stale or private actions.
