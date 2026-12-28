# 0155. One module builds every workflow id

Date: 2026-12-28

Status: accepted


## Context

Keiro 0.28 made `WorkflowId` and `WorkflowName` abstract. An id may not hold `:`
or `#`, because Keiro uses both to delimit the names it derives from an id: two
different runs could otherwise share one journal stream. Keiro parks a stored
instance whose id holds either character and never runs it again.

Shikigami joined the parts of its composite ids with colons. A coding-agent
step ran as `<run>:coding-agent:<generation>:<key>`, and conversations, declared
tool steps, mandates and mandate cycles did the same. None of those could start
under the new release.


## Decision

**`Shikigami.Workflow.Identity` builds every workflow id, and nothing else
encodes one.**

* A composite id is a scope and its coordinates joined with `~`. Each coordinate
  is percent-escaped for `%`, `:`, `#` and `~`. Different coordinates therefore
  never share an id, and the parts can be read back.
* An id that was already a single valid value keeps its bytes. Agent runs,
  delegated runs, approvals, executions and worker sessions do not move.
* Text from a caller, a document or a database column goes through
  `checkWorkflowId` or `parseWorkflowId` and is refused when Keiro would refuse
  it. `knownWorkflowId` is only for text the program chose.
* `Shikigami.Workflow.StepChild` owns the step-child form
  `<run>~coding-agent~<generation>~<key>`, and still reads the colon form.
  `shikigami local runs`, its artifact list and `shikigami admin runs show` keep
  working on finished runs.
* A run that journaled a step child under its colon id replays the recorded
  outcome. If the journal holds the child but no outcome, the run fails with an
  instruction to cancel it and start again. It never launches the step twice.

This replaces the id format in
[ADR 18](0018-a-workflow-that-ends-is-re-keyed-by-epoch.md). The epoch rule in
that record is unchanged.


## Alternatives rejected

* **Hash every composite id into a UUID.** Always valid, but the epoch, parent
  and step key could no longer be read from the id, and operators read them.
* **Rename the stored ids.** The id is part of stream names, step labels and
  derived awakeable ids. Finished runs need reading, not running.
* **Let a `patch` choose the format.** The old format cannot start at all, so
  the old branch would only ever fail.


## Consequences

An attempt directory keeps its name, because the directory name already replaced
every such character with `_`.

A step in flight during the upgrade is the one case that does not continue by
itself. Finish such runs on the old release first; the
[rollout procedure](../operations/keiro-0.29-rollout.md) lists them.
