---
type: Improvement Request
title: "Serve the start, attempt and evidence source of a current wait"
description: "Let the run graph say since when each step has been waiting, which attempt it is and which owner observed it, or that these are unknown."
status: proposed
origin: mori://shinzui/shikigami-ui
timestamp: "2026-12-31T23:58:58Z"
requestId: IR-36
generated:
  by: claude-code/claude-opus-5-6
  at: "2026-12-31T23:58:58Z"
acceptanceCriteria:
  - id: AC-1
    statement: "Each step of a wait reports when its current state began, or null when the owner did not retain that time."
    verification: "Hold a run in one wait across a lease change, a refresh and a restart. The time stays the same, and it changes when a different wait begins."
  - id: AC-2
    statement: "A step that is retried reports its attempt number under a documented meaning."
    verification: "Let an execution fail twice and compare the number with the retained attempts in the timeline."
  - id: AC-3
    statement: "Each step names the kind of owner evidence that supports it, from a closed documented set."
    verification: "Exercise a waiting child, a pending approval, a retry, a timer and an unexplained wait, and compare each with the published schema."
  - id: AC-4
    statement: "The new fields reveal nothing about a step that the operator may not read."
    verification: "Compare a restricted view of a hidden wait with a wait that has no known cause. They have the same fields and values."
reviews: []
links:
  - mori://shinzui/shikigami-ui/okf/designs/concepts/BRIEF-1
---
# Serve the start, attempt and evidence source of a current wait

How long something has been waiting is the first thing an operator asks after what it waits for. The
console's specification shows it with each step, as in "Waiting since 14:11 UTC" and "Attempt 2 · retry
timer elapsed" (`mori://shinzui/shikigami-ui/docs/initial-spec`, section 7.2), together with the source
of the evidence.

`VisibleNode` in `shikigami-core/inspection/Shikigami/Inspection/Operations/Contract.hs` has `key`,
`state`, `reason` and `deadline`. `RunSummary.since` is the time of admission, which says nothing about
the current wait. A run admitted six days ago may have begun waiting a minute ago.

The three facts are not equally easy:

- **Attempt.** The workflow row that the graph reads already holds a count of attempts. What it counts
  has to be documented before it is shown.
- **Start of the wait.** The row's update time is not a safe substitute, because other changes can move
  it. If no owner retains the time a wait began, null is the right answer, and retaining it may belong
  upstream in `mori://shinzui/keiro`.
- **Evidence source.** The reader knows which observation explained each step, and the response does not
  say so.

They can be delivered separately, starting with the start of the wait.

## Until then

The console shows the state, the reason and the deadline, and does not present the time of admission as
the start of a wait. The timeline can show retained events, but a client must not derive the start of a
wait from them.
