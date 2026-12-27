# 0056. Context summaries are accepted, accounted model operations

Date: 2026-10-28

Status: accepted

## Context

Context selection can omit complete history groups to fit a pinned byte ceiling.
An optional model-assisted summary must survive a crash and explain which source
it summarized. Treating it as an unrecorded preprocessing callback could spend
unbounded allowance or sample different context after restart.

## Decision

Only a snapshot whose policy enables summaries may admit one. The driver admits
a `ModelSummary` operation through the same operation, queue, actual-attempt and
accounting boundaries as ordinary model work. Its output ceiling is explicit and
the existing model-turn ceiling includes it. A summary request has no tools.

Protected model inputs carry optional versioned provenance: the previous regular
model-input reference, an accepted summary reference, or the digest of the source
being summarized. The extension is omitted when absent, preserving historical
format-1 bytes and readers. A summary reference names its operation, accepted
outcome and source digest. Restart reuses the accepted summary for that exact
source; it never resamples it as a replay convenience.

The summary request preserves the initial user anchor and original system prompt.
It includes complete omitted groups and a factual-summary instruction. If those
required source groups do not fit, admission refuses explicitly. Signed or opaque
continuations remain mandatory in the ordinary context and are not replaced by
summary prose. Only a nonblank plain-text reply with a valid header, normal Stop and no failure enters the following
context as labeled data. Its source is retained separately. It grants no tools,
model settings, root resources or permissions. A summary that requests tools or
returns an invalid result fails visibly instead of dispatching tools or entering
an unbounded summary-repair loop. A token cutoff remains an accounted attempt
even if it returned plausible text. Ordinary answer policies are independent.

New Skill admissions freeze the model window, output reservation and byte
estimator. Coverage partitions the original source before the summary call,
reserving space for the actual encoded label and text. A repair also retains
the response reference and mandatory correction. The execution store derives
the same selection under lock and verifies the summary continuation on both
ordinary and late receipts. A repair summary returns to validation of the
original response. Only the repair spends a repair slot. Historical snapshots
omit the marker and keep the original selection rule.

## Alternatives rejected

An unrecorded summary would make restart nondeterministic. Giving it a separate
allowance would let compaction reset model budgets. Silently trimming its required
source would claim coverage it did not receive. Replacing raw history with its
prose would discard the evidence needed to reproduce the context decision.

## Consequences

Summaries remain disabled by default. Enabling them spends ordinary model turns
and actual attempts; a near-exhausted execution may have no allowance for another
answer after summarization. Protected coverage is bounded by the source message limit.
Accepted raw payloads retain their existing lifecycle.

## References

- [Plan 83](../plans/83-recover-durable-model-and-tool-turns-with-composed-policies.md)
- [ADR 0053](0053-execution-lifecycle-and-protected-replay-share-an-atomic-boundary.md)
- [ADR 0055](0055-execution-drivers-rotate-around-accepted-work.md)

## Background summaries (2026-12-27)

The optional worker producer accepts a model summary under its own operation
and attempt identities outside the ordinary position index. A later foreground
turn can reuse that result only with a verified lossless append and a fresh
budget check. The synchronous producer keeps its existing cursor position.
Both charge the model budget even when their prose is unusable. See
[ADR 151](0151-summary-settlement-and-context-adoption-are-separate-decisions.md).
