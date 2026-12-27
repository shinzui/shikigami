---
id: 29
slug: subscribe-to-live-agent-task-graphs
title: "Subscribe to live agent task graphs"
kind: master-plan
created_at: 2026-12-26T21:25:26Z
intention: "intention_01mat3wywqe16btdr1h4vwze1e"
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
      note: "Plan 159 M2 is accepted. Align both consumers with the delivered graph and specify the visibility and recovery handoff."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T15:28:34Z
      mode: "update"
      note: "Mark Plan 159 M2 accepted and coordinate scoped projection, recovery and inspection checks under proposed ADR 152."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T16:04:08Z
      mode: "implement"
      note: "Coordinate local watch and authenticated inspection acceptance."
---

# Subscribe to live agent task graphs

This MasterPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.


## Vision & Scope

An operator watching an admitted run with a retained workflow can see what holds it up.
The graph follows the foreground path from the run to an execution or approval, including an
approval under an execution. Retries, timers, uncertain effects and a confirmed wait for a
background summary appear on the responsible node. A local terminal and an authenticated
inspection client can both recover a fresh view after losing updates.

The graph describes confirmed dependencies at observation time. It does not promise every intermediate
transition. Keep this work read-only and limited to one run per view. Exclude cross-run scheduling,
mutation controls, a new event log, a browser application and changes to public agent endpoints.


## Decomposition Strategy

Start with an end-to-end local watch to prove that the existing explanation can drive a useful, bounded
stream. Then attach the same producer to the isolated inspection host. This avoids maintaining a second
interpretation of workflow state or polling the database once per connected socket.

[ADR 21](../adr/0021-operator-verbs-wrap-the-owning-library.md) and
[ADR 49](../adr/0049-public-run-status-composes-owner-reads-and-admission-receipts.md) put lifecycle
reads with their owners. [ADR 30](../adr/0030-an-approval-request-is-a-durable-child-workflow.md)
separates an approval id from the authority to decide.
[ADR 71](../adr/0071-first-release-inspection-is-an-isolated-administrative-runtime.md) keeps
administrative traffic in a separate component and pool.
[ADR 145](../adr/0145-one-front-door-routes-planes-and-each-plane-keeps-its-executable.md) keeps local
commands in their plane. Use `mori://composewell/streamly/packages/streamly-core` for serial refresh and
transformation. Give subscription lifetime and bounded fan-out to the host through scoped workers and
STM, Haskell’s transactional memory. Reuse the wake signal in `mori://shinzui/keiro/packages/keiro` and
the inspection budgets in `mori://shinzui/keiro/packages/keiro-ops-http`. The existing Keiro feeds have
their own fixed names and payloads.

[ADR 149](../adr/0149-operator-reads-follow-owner-evidence-and-visibility.md) requires current
evidence for each wait and action. [ADR 151](../adr/0151-summary-settlement-and-context-adoption-are-separate-decisions.md)
distinguishes a foreground wait from concurrent work. [ADR 152](../adr/0152-live-run-graphs-share-only-authorized-observations.md)
defines what can be shared across viewers and how to recover a view.


## Exec-Plan Registry

| # | Title | Path | Hard Deps | Soft Deps | Status |
|---|-------|------|-----------|-----------|--------|
| 1 | Watch a bounded run graph through shared Streamly updates | [docs/plans/165-watch-a-bounded-run-graph-through-shared-streamly-updates.md](../plans/165-watch-a-bounded-run-graph-through-shared-streamly-updates.md) | [Plan 159 M2](../plans/159-explain-which-dependency-is-holding-an-agent-run.md) (accepted) | None | Complete |
| 2 | Serve live task graphs on the authenticated inspection listener | [docs/plans/166-serve-live-task-graphs-on-the-authenticated-inspection-listener.md](../plans/166-serve-live-task-graphs-on-the-authenticated-inspection-listener.md) | EP-1 | None | Complete |


## Dependency Graph

[Plan 159](../plans/159-explain-which-dependency-is-holding-an-agent-run.md) through M2 is complete.
Its read-only `explainRun` and local evidence checks unblock EP-1. [Plan 164](../plans/164-run-speculative-summaries-alongside-foreground-skill-work.md)
also supplied a summary wait fixture. It adds coverage without a new prerequisite.

Complete EP-1 before starting EP-2. The local command proves the same subscription, visibility,
recovery and cleanup contract that the listener consumes. This leaves a usable local feature
even if inspection deployment is postponed.


## Integration Points

EP-1 owns `Shikigami.AgentRun.TaskGraph` and `Shikigami.AgentRun.Watch`, including the two
display policies, identifiers, snapshot and change format, reducer, shared workers and release.
Use `shikigami-core/src/Shikigami/AgentRun/Explanation.hs` as the sole source of dependency
facts. EP-1 tests a real suspended approval with two local subscribers, resolves it through
the owner and withholds notifications. Both must lose the action on one shared refresh before
resume. A separate administrative view must never expose the action or the underlying review id.

EP-2 owns the server mount, authenticated HTTP and WebSocket envelopes, admission and delivery.
Supply EP-1 with a scoped inspection reader and limits. Compare a fresh GET and the first socket
snapshot against the same suspended approval scenario before adding protocol variants. Repeat
after a dropped update and reconnect while another subscriber remains. Compare the projected
graph after relabelling opaque child references and excluding observation time and stream
coordinates. A poll has no socket sequence.

In `shikigami-core/shikigami-core.cabal`, EP-1 owns the internal producer, main re-exports and
core tests. EP-2 adds the adapter only to the inspection component. In `api-baseline/surfaces.dhall`,
EP-1 owns local help and core exposure changes. EP-2 owns the inspection contract and its
compatibility examples. Preserve existing agent API and native feed formats.
EP-1 documents recovery in the
[local guide](../user/local-operator.md). EP-2 documents the same rules and listener limits in
[inspection operations](../operations/inspection.md). Follow the recovery precedents in
`mori://shinzui/keiro-ui/okf/adrs/concepts/ADR-2` and `mori://shinzui/keiro-ui/okf/adrs/concepts/ADR-12`
without requiring UI work. Record each child's evidence in ADR 152 and review its status at integration.


## Progress

2026-12-27. Both plans and their integration checks passed. The local command
and server inspection listener recover from missed updates. A stalled socket
left the ordinary workflow and its healthy viewer free to finish. The listener
released graph workers, reads, queued bytes and connections before store teardown.

## Surprises & Discoveries

The explanation returns at most three nodes and two edges. Its 100-row limit bounds child
lookups. A metadata-only read skips the inbox but still includes child identifiers. In
`shikigami-core/src/Shikigami/Agent/Approval.hs`, `approvalWorkflowId` uses the review id
directly. Both node keys and edge endpoints need the restricted projection.

A new subscriber may arrive during the last read of a running workflow.
Only viewers registered before sampling can use that result. The shared
worker takes another sample for later arrivals, including after completion.

The idle CLI case stalled in both acceptance runs (FRIC-162 and FRIC-163 in
`docs/friction-log/`). [IR-33](../improvement-requests/bound-idle-cli-session-cleanup.md)
tracks bounded cleanup and reliable observation of the final event.

## Decision Log

2026-12-26. Use Streamly inside the shared producer and keep delivery concerns at the edges. Polling
remains authoritative because store notifications can be coalesced or missed. A disconnected client can
always start again from a snapshot.

2026-12-27. Keep the two deliverables and whole-child dependency. Both transports must consume
one scoped projection, since dropping the local action alone still exposes private identifiers.

2026-12-27. Accept ADR 152. Bind display policy and evidence to the registry.
Share read and connection limits with native inspection. Charge delivery to
one queue per socket and include the frame being written in its limits.


## Outcomes & Retrospective

Both entry points follow confirmed waits on one admitted run. The local trial
withdrew an answered approval before resume. The inspection trial reproduced
the same transition without disclosing the review id or action. Two sockets
shared a producer. After one viewer discarded an update and reconnected,
its new snapshot agreed with a fresh poll. This work adds no event history,
mutation authority or change to the public agent API.

The integration suites, kernel checks, Keiro gate and all 25 baseline surfaces
passed. The new administrative protocol is provisional and report-only.
FRIC-162 and FRIC-163 in `docs/friction-log/` were promoted to IR-33. Waiting
for the end event in the idle fixture removed the observed teardown race.
