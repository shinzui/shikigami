---
type: Use Case
title: Supervise agent runs
description: Locate a blocked run, decide whether to intervene and recover the outcome of a reviewed command without duplicating work.
generated:
  by: process:codex
  at: "2026-12-28T23:15:00Z"
useCaseId: UC-2
status: draft
timestamp: "2026-12-28T23:15:00Z"
origin: mori://shinzui/shikigami
tags: [operations, approvals, recovery]
themes: [autonomous-work]
jobs:
  - name: diagnose-wait
    actor: on-call operator
    situation: a run looks quiet while other work continues
    motivation: distinguish a real dependency from incomplete or stale observations
    outcome: identify the responsible run, visible wait and limits of the evidence
  - name: intervene-once
    actor: authorized reviewer or supervisor
    situation: a pending decision or an incident requires action
    motivation: affect only the reviewed work and retain a decision across a lost connection
    outcome: recover an attributed receipt or report which effects remain uncertain
features:
  - name: scoped-run-observation
    description: Discover admitted runs and relate current waits to retained activity, usage and alerts.
    status: delivered
    owners: [mori://shinzui/shikigami]
    jobs: [diagnose-wait]
    acceptance: A scoped reader sees only authorized dependencies and can refresh after a stale view without interpreting missing data as success.
  - name: bound-approval-decision
    description: Decide a live approval through the operator inbox.
    status: delivered
    owners: [mori://shinzui/shikigami]
    jobs: [diagnose-wait, intervene-once]
    acceptance: Competing answers and the timer settle at most one decision and the delivery outcome remains independently observable.
  - name: reviewed-command-recovery
    description: Preview the affected work, confirm under current grants and recover a retained receipt.
    status: delivered
    owners: [mori://shinzui/shikigami]
    jobs: [intervene-once]
    acceptance: New children invalidate a stale cancellation preview and an interrupted command can be checked by its original operation reference.
improvementRequests: []
---

# Supervise agent runs

An operator sees a quiet run during [adaptive delivery](adaptive-autonomous-delivery.md).
The next step depends on whether a worker needs a decision, another assignment
is still running, or the operator has only a partial view. This
[autonomous work](themes/autonomous-work.md) scenario also applies to a single
scheduled or manually started agent.

## Journey

1. Open [agent operations](../user/agent-operations.md) for the intended
   deployment. Filter the fleet to waiting runs. Compare the observation time
   and coverage with the latest attention finding.
2. Open the run graph. Follow a verified child to its own run. Compare the
   current wait to the timeline, usage and any pending review. A historical
   tool call or a quiet-work advisory alone is insufficient reason to cancel.
3. If an approval is pending, review its consequence and deadline. An
   authorized reviewer can confirm an answer. Check the parent outcome and
   output receipt afterward.
4. During an incident, choose the intended effect. To prevent new admissions
   across a resource root, preview a root stop. To wind down one verified
   tree, review a run cancellation. Confirm only if the affected work still
   matches the incident. Closing an idle worker or continuing a handoff
   requires its own eligible owner and grant.
5. If the client disconnects, recover the original operation from personal
   command history. Report unresolved targets, downstream delivery and held
   costs separately. Leave final artifact acceptance to the objective owner.

## Acceptance scenarios

| Situation | Expected observation | Evidence |
| --- | --- | --- |
| A viewer loses a graph update or sees only part of the fleet | The client replaces stale state from a snapshot. A missing child cannot prove completion. | [Scoped observation](../capabilities/agent-operations-observation.md) |
| Two reviewers answer the same ask | Only one answer wins. A decision receipt can coexist with a later delivery failure. | [Competing reviewers](../../shikigami-server/test/Shikigami/OperationsApprovalsSpec.hs) and [stock recovery](../evidence/operations/README.md) |
| A child arrives between preview and confirmation | The old preview conflicts. The operator reviews the changed scope before acting. | [Gateway and recovery trials](../evidence/operations/README.md) |
| The server stops during a command | Read the original receipt. A read cannot dispatch work. Distinguish already terminal targets from operator cancellations. | [Reviewed supervision](../capabilities/reviewed-agent-supervision.md) |

## Qualification boundary

The [stock trials](../operations/shikigami-ui.md#recorded-stock-profile)
covered two operators and four subscriptions on one macOS arm64 server.
The Linux probe covered versions and migrations. The scenario stays draft
for managed use. A site still needs to qualify its gateway, topology,
capacity and any optional workspace owner. The contract supplies no browser
application. [MasterPlan 30](../masterplans/30-expose-agent-operations-for-shikigami-ui-from-observation-through-production-supervision.md)
records the implementation and qualification work.
