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
---

# Subscribe to live agent task graphs

This MasterPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.


## Vision & Scope

An operator watching one admitted agent run sees a bounded graph of its current tasks and waits.
Approvals, execution children, retries, timers, uncertain effects and completion update as their owners
change. A local terminal and an authenticated inspection client can both recover a fresh view after
losing updates.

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


## Exec-Plan Registry

| # | Title | Path | Hard Deps | Soft Deps | Status |
|---|-------|------|-----------|-----------|--------|
| 1 | Watch a bounded run graph through shared Streamly updates | [docs/plans/165-watch-a-bounded-run-graph-through-shared-streamly-updates.md](../plans/165-watch-a-bounded-run-graph-through-shared-streamly-updates.md) | None | None | Not Started |
| 2 | Serve live task graphs on the authenticated inspection listener | [docs/plans/166-serve-live-task-graphs-on-the-authenticated-inspection-listener.md](../plans/166-serve-live-task-graphs-on-the-authenticated-inspection-listener.md) | EP-1 | None | Not Started |


## Dependency Graph

The external prerequisite for EP-1 is
[Plan 159](../plans/159-explain-which-dependency-is-holding-an-agent-run.md) through M2. Its bounded,
owner-verified dependency nodes and read-only explanation supply the graph. EP-2 requires all of EP-1
including the visibility tests, subscription lifetime and local consumer. This order leaves a useful
local feature if inspection deployment is postponed. Cost reporting and background compaction can
proceed independently.


## Integration Points

EP-1 owns the transport-independent graph, stable identities, visibility filtering, change detection,
worker registry and recovery semantics. Start with a real suspended approval and two subscribers.
Resolve it through the owning workflow, drop the wake and require both subscribers to converge through
one shared refresh. This tests the most uncertain interface before introducing HTTP.

EP-2 supplies the restricted administrative reader, shared read admission, connection policy and wire
encoding. Exercise its poll response and the first socket snapshot against the same EP-1 fixture before
expanding protocol cases. An administrative client never receives private local hints, approval tokens
or protected operation data. Visibility is part of the sharing key.

EP-1 records the snapshot, scoped identity and wake semantics in an ADR. EP-2 records the new display
grant, limits and shutdown responsibilities alongside
[ADR 71](../adr/0071-first-release-inspection-is-an-isolated-administrative-runtime.md). Keep the
distinction between an authoritative bounded read and a transient update in both operator guides. Use
the recovery model in `mori://shinzui/keiro-ui/okf/adrs/concepts/ADR-2` and
`mori://shinzui/keiro-ui/okf/adrs/concepts/ADR-12` without requiring upstream UI work.


## Progress

Both children are planned. EP-1 awaits the explanation reader. Final acceptance requires the local
watch, a real authenticated listener, agreement with a fresh read after missed updates, and evidence
that slow clients cannot block workflow progress or retain inspection resources after shutdown.


## Surprises & Discoveries


## Decision Log

2026-12-26. Use Streamly inside the shared producer and keep delivery concerns at the edges. Polling
remains authoritative because store notifications can be coalesced or missed. A disconnected client can
always start again from a snapshot.


## Outcomes & Retrospective
