# 0152. Live run graphs share only authorized observations

Date: 2026-12-27

Status: Accepted under [MasterPlan 29](../masterplans/29-subscribe-to-live-agent-task-graphs.md).

## Context

[ADR 149](0149-operator-reads-follow-owner-evidence-and-visibility.md) lets a local operator
inspect a pending review. Omitting the inbox reader removes that action, but the explanation
still names the approval workflow by its review id. Sending the explanation unchanged would
also put that id in edge endpoints. A second viewer can arrive after a decision, a deadline
or a failed refresh, while an earlier snapshot remains in memory.

## Decision

Project the owner read for one trusted display scope before caching, comparing or broadcasting
it. Only equivalent views of the same run on the same store may share a producer. Bind local
evidence to the operator's inbox. Under [ADR 71](0071-first-release-inspection-is-an-isolated-administrative-runtime.md),
the server inspection role may show the requested run, lifecycle, coverage, observation time
and confirmed dependency structure with owner kinds, generations, states, safe reasons and
deadlines. Use opaque child references scoped to the view. Keep raw child ids, local actions,
tokens, prompts and replay data out of every administrative representation. The credential
grants no new operation on a run.

A subscription starts from a successful observation. Apply a change only to its exact stream
and base sequence. A partial observation can replace a view without proving a dependency ended.
A stale read invalidates actions and cannot confirm completion. Recover with a new snapshot
after lost continuity. Store notifications only prompt a read. Keep a periodic read while
subscribed, bounded by the host's limits, and release the producer on last detach.

Each registry binds one immutable reader, including its evidence source, display policy
and options. A viewer supplies only a run id. Register before sampling and give each
new viewer the first observation begun after registration. Prepare frames within the
host read budget. Publish with nonblocking queue offers and keep network delivery
outside that budget. Neither a full queue nor a slow read extends an action deadline.

## Alternatives rejected

Filtering the final JSON leaves private identities in cached changes and risks sharing
local evidence across callers. A notification cursor cannot recover a missed transition
or establish whether a deadline expired. Polling once per socket multiplies owner reads
with viewer count.

## Consequences

The local command and inspection adapter can share projection and recovery rules. Fresh
HTTP reads and separate subscriptions can use different aliases for equivalent graphs.
Compare their visible structure after relabelling. A client needing history or authority
to act must use the owning service. The listener retains its dedicated pool and existing
authentication boundary. No public agent route or durable cursor is added.

[Plan 165](../plans/165-watch-a-bounded-run-graph-through-shared-streamly-updates.md)
confirmed that one fallback read withdraws an answered approval for two local
viewers before resume. [Plan 166](../plans/166-serve-live-task-graphs-on-the-authenticated-inspection-listener.md)
confirmed the same restricted view over HTTP and sockets after a missed update.
The listener tests also verified schema invalidation, cross-protocol admission
and a healthy viewer reaching completion beside a blocked writer.

Only server inspection mounts these routes. Require the existing administrative
bearer and explicit Origin policy before either graph operation. Share read and
connection capacity with native feeds while keeping a separate graph registry.
HTTP admission includes response delivery. Socket reads release the permit
before sending. Charge each connection for every pending and in-flight frame.
Overflow ends the affected subscription with a resync notice or closes the
connection. A fresh poll has no stream coordinates and cannot seed a delta.
