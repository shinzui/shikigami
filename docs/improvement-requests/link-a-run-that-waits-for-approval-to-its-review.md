---
type: Improvement Request
title: "Link a run that waits for approval to its review"
description: "Give an authorized reader of a run the reference of the review it waits for, so a reviewer can go from the wait to the decision."
status: proposed
origin: mori://shinzui/shikigami-ui
timestamp: "2026-12-31T23:58:58Z"
requestId: IR-35
generated:
  by: claude-code/claude-opus-5-6
  at: "2026-12-31T23:58:58Z"
acceptanceCriteria:
  - id: AC-1
    statement: "An operator who may read both the run and the review receives the review's reference with the current wait."
    verification: "Read a run that waits for an approval and open the returned reference through `GET /approvals/{review}`. Repeat for a run whose execution waits."
  - id: AC-2
    statement: "An operator who may not read the review receives no reference and no sign that one was withheld."
    verification: "Compare the response with that of an unexplained wait, over HTTP and over the graph subscription."
  - id: AC-3
    statement: "The reference is present only for the wait that is current."
    verification: "Resolve the review, let its deadline pass and start a second review on the same run. The first reference is never served with the second wait."
reviews: []
links:
  - mori://shinzui/shikigami-ui/okf/designs/concepts/BRIEF-1
---
# Link a run that waits for approval to its review

An operator who opens a run and sees that it waits for an approval needs to reach that review. This is
the step between investigating and deciding in
`mori://shinzui/shikigami/okf/use-cases/concepts/UC-2`.

The run views do not provide the link. A graph node carries `key`, `state`, `reason` and `deadline`,
and its key is an alias that must not be used for navigation. `restrict` in
`shikigami-core/inspection/Shikigami/Inspection/Operations/Live.hs` removes the node's action, which is
right for a wake token but leaves nothing in its place. A relation of the kind `approval` has a `run`
field for a child run and no field for a review.

An optional review reference on the approval node, or on the run's detail, would be enough. It should
use the reference that `GET /approvals` already serves, with the same check for `reviews.read`. It
grants nothing: the review is authorized again when it is opened.

## Until then

`ApprovalItem` names its run, so a client can read the whole approvals list and look for an entry whose
`run` equals the open one. That costs a scan of every page for each run, fails when the run's reference
has expired between the two reads, and cannot tell a missing entry from one that is hidden.
