---
type: Improvement Request
title: "Show why a peer conversation went quiet"
description: "Let an operator see what became of each message and each wake in a conversation, which names were refused and which wake limit applied, so silence can be explained from the record."
status: proposed
origin: mori://shinzui/shikigami-ui
timestamp: "2027-01-01T20:33:31Z"
requestId: IR-37
generated:
  by: claude-code/claude-opus-5-6
  at: "2027-01-01T20:33:31Z"
acceptanceCriteria:
  - id: AC-1
    statement: "For each person's message that addressed an agent, and for each granted wake, the record gives a state from a closed documented set and the time that state began. The set tells apart not picked up, queued, running, answered and failed."
    verification: "Stop the worker after a wake is granted, then start it. The state and its time follow the wake from not picked up to answered, including before the woken agent has a lane."
  - id: AC-2
    statement: "A reply that named an agent it may not address shows the refused name, and is distinguishable from a reply that named nobody."
    verification: "Give an agent an empty `mayAddress`, have it begin a line with `@` and a peer's name, and compare the record with that of a reply without a name."
  - id: AC-3
    statement: "Each round gives the wake limit that applied to it."
    verification: "Reach a limit of 1, raise the setting to 6 and restart. The earlier round still reports 1."
  - id: AC-4
    statement: "A reader who is not told the causes explains all eight recorded cases from the record alone."
    verification: "Repeat the cases in docs/evidence/plan-182/quiet-conversations.md and give a new reader only the records and the guide's field meanings."
  - id: AC-5
    statement: "The record still holds no message text."
    verification: "Put marker text in messages and replies and search the command's text and JSON output for it."
reviews: []
links:
  - mori://shinzui/shikigami-ui/docs/initial-spec
---
# Show why a peer conversation went quiet

An operator is told that agents stopped answering in a thread and wants to know why.
`shikigami admin conversations show` explains the two stops that were designed: a reply that addressed
nobody, and a round that used up its wakes. In a
[test of eight cases](../evidence/plan-182/quiet-conversations.md), a reader who had only the record
explained four. It took a refused name for a normal finish and was certain of it, and took a stopped
worker and two dead threads for work in progress.

## What is missing

- **What became of a message or a wake.** `granted` records a permission. Nothing records whether the
  peer was reached, is running or answered. A message whose first turn has not been answered leaves only
  a lane, with no time.
- **Names that were refused.** `decideReply` in `shikigami-core/src/Shikigami/Agent/Conversation.hs`
  logs them as `conversation.address_not_permitted`. The stored decision is `none`, as for a reply that
  named nobody.
- **The limit that applied.** `RoundView` has `wakesUsed` and no limit, and the setting can change later.

The state belongs to the message or the wake, and not to the agent's lane. In the stopped-worker case
the woken agent had no lane yet, so a state on lanes would have had nothing to show.

A refused name is text that an agent wrote. It should be bounded in number and length, and shown as
plain text.

## Relation to plan 182

[Plan 182](../plans/182-tell-the-thread-and-the-operator-when-a-conversation-turn-fails.md) records
failed turns with their cause and keeps the thread usable. This request builds on that and should not
add a second record of failures. It covers what plan 182 does not: work that has not started or not
finished, refused names and the limit.

## Until then

Read the worker's log for `conversation.address_not_permitted`, and compare the run queue, the
conversation workflows and `shikigami.execution_attempts` by hand.
