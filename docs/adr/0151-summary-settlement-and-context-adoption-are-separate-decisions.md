# 0151. Summary settlement and context adoption are separate decisions

Date: 2026-12-27

Status: accepted under [MasterPlan 28](../masterplans/28-compact-durable-skill-context-in-the-background.md).
The synchronous rules in [ADR 56](0056-context-summaries-are-accepted-accounted-model-operations.md)
remain in effect.

## Context

A worker may finish summarizing older messages after a tool exchange has committed or the run
has ended. The provider attempt still costs resources. Only the foreground driver knows which
messages and tool definitions the next request must include.

## Decision

For opted-in durable Skills, bind each summary to the exact protected request and its original
history. Reuse requires proof that the current history descends from that source, preserves the
covered groups and retained tail, and has crossed no repair or intervening compaction. The current
input has its own digest and coverage. Derive its menu and page notices from accepted owner facts
under [ADR 150](0150-model-facing-tool-views-carry-no-authority.md). Summary text supplies no
authority and cannot satisfy [repair or completion](0148-execution-owns-evidence-for-repair-and-completion.md).

Accept background work separately from the ordinary cursor. Charge the same model-turn allowance,
assignment and resource root, and use the same [capacity control](0109-runtime-capacity-admission-shares-accepted-attempt-fences.md).
Settle the exact fenced attempt even if adoption becomes impossible. Preserve uncertain charges
until the owner reconciles them. Only a recorded foreground wait can receive a wake for its
generation or appear as a dependency under [ADR 149](0149-operator-reads-follow-owner-evidence-and-visibility.md).

Only foreground admission may consume a ready result. Recheck the source, current request bounds
and execution state under lock. Commit the result reference, current coverage, input and consumption
together under [ADR 53](0053-execution-lifecycle-and-protected-replay-share-an-atomic-boundary.md).
Replay returns that input without another debit.

The synchronous producer stores a versioned prefix with the summary input.
A snapshot commitment and predecessor reference identify the partition.
Ordered groups commit to message positions as well as content so identical
messages remain distinct. A subsequent cut refers to the earlier partition
through the accepted input. Verification walks only intervening lossless
turns and derives the new suffix from their replies and tool receipts.
The summary keeps its original source digest. The consuming turn records
its own source digest, predecessor and complete partition. Unmarked inputs
still require exact digest equality.

The driver uses the existing observation await and a distinct recorded
action for the join. Its candidate, revision, generation and protected wake
reference must still match at notification. The first deadline survives
rotation. A duplicate ordinary receipt cannot complete a summary wait.
A timed-out dispatch can only settle accounting. Only undispatched work
may be withdrawn and replaced through ordinary selection.

## Alternatives rejected

Comparing only the original whole-window digest rejects every append. Ignoring it allows changed
history to pass. A second ordinary operation at the same position competes for the driver's cursor.
Dropping a stale attempt from accounting understates spend.

## Consequences

Deploy compatible readers before enabling writers. Keep existing snapshots on their original
selection rules. [Plan 163](../plans/163-bind-reusable-summaries-to-a-verified-prefix-of-skill-history.md)
exercises the synchronous contract in the PostgreSQL transcript suite.
It reopens the accepted input twice, compares it with uninterrupted
selection, and follows two successive cuts through their predecessor.
A separate append check uses a stored answer and a simulated lossless
link because blocking admission cannot advance during the summary.
[Plan 164](../plans/164-run-speculative-summaries-alongside-foreground-skill-work.md) uses a migrated
execution with two provider barriers. The tool receipt commits while the
summary is still blocked. Two adoption proposals then produce one acceptance
whose messages equal the blocking control. Usage retains one summary attempt
through restart, adoption and replay. The reverse completion order, a real
timer with an unresolved send, wake replacement and cancellation also run
against the owner stores. A stopped worker releases its permit but keeps
the unknown charge until the exact late receipt arrives. A discovery run
prepares a candidate before a tool search, then adopts after the first
page read. The new request retains the advanced cursor without reoffering
the expired search match.
