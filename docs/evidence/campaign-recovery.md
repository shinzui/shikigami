# Recovery of a two-repository gated campaign

[Plan 158](../plans/158-exercise-gated-campaigns-at-every-durable-restart-boundary.md)
uses the [gated review bundle](../../agents/playbooks/gated-review.dhall),
a fresh migrated PostgreSQL database per example and two disposable Git
repositories. The controller, grant, workflow, child, process recovery,
settlement and status paths are real. A local launcher replaces the vendor
CLI, runs the declared Git probes and changes only `README.md`. The
notification and inline output adapters keep separate invocation and effect
records in the temporary fixture directory.

## Reproduction

From the repository root in the development shell, run the full matrix
and the ordinary PostgreSQL suite separately.

```bash
SHIKIGAMI_CAMPAIGN_FULL=1 cabal test shikigami-core-postgres-test --test-show-details=direct --test-options='--num-threads=1 -p CampaignRecovery'
cabal test shikigami-core-postgres-test --test-show-details=direct --test-options='--num-threads=1'
```

## Boundary inventory

[CampaignRecoverySpec](../../shikigami-core/test-postgres/Shikigami/CampaignRecoverySpec.hs)
generates a `Before` and an `After` case for each name below. Use both
`0-` and `1-` for `N-`. For example, `1-review-answer After` loses the
acknowledgement of the second resolution. The test scope starts at
`outcome-contract` after common session setup. It covers this campaign's
successful path and separately exercises the failure controls below.

| Test prefix | Ordered names | Points | Cases |
| --- | --- | ---: | ---: |
| Parent admission | contract, bundle, recall | 3 | 6 |
| N-coding- | spawn, input, admit, intent, effect, receipt, commit, settle, done, wake | 20 | 40 |
| N-tree-after- | spawn, input, admit, intent, effect, receipt, settle, done, wake | 18 | 36 |
| N-branch- | spawn, input, admit, intent, effect, receipt, settle, done, wake | 18 | 36 |
| N-review- | spawn, input, token, ask, notification, answer, done, wake | 16 | 32 |
| Parent completion | verdict, outputs, sinks, inline, delivery, learning, session, finish, terminal | 9 | 18 |
| Total | | 84 | 168 |

The parent starts with `outcome-contract`, `playbook-admission` and
`recall-playbook-learnings`. Each repository finishes before the next starts.
The parent ends with `run-outcome`, `resolve-outputs`, `dispatch-sinks`,
the inline effect, `deliver-outputs`, `record`, `complete`, `record-finish`
and workflow completion.

[RecoveryBoundary](../../shikigami-core/test-postgres/Shikigami/RecoveryBoundary.hs)
intercepts the transaction that changes a selected journal result from
absent to present. It rolls back the transaction or discards the committed
acknowledgement. A separate connection verifies visibility. Recovery opens
a new pool and driver with the original run id. The scenario fails on any
unreached cut, with a 90-second limit per campaign.

* A link is absent after the preceding result and present before the
  parent spawn journal commits. The child records its own input and
  terminal result. Updating the child link and recording the parent
  result wake share one transaction.
* Admission precedes the intent file. At the effect barrier the launcher
  has started and the receipt file is still empty. The helper acknowledges
  its position around the mutation or probe and is released and reaped
  independently of the interrupted driver. The child journals the
  recovered receipt in `attempt`. Git publication is separately observed
  on both sides of the real commit before `settle` commits.
* Gate evaluation is derived. For each `each-repository.N.review`, the
  adjacent writes are the [branch result and review spawn](../../shikigami-core/test-postgres/Shikigami/CampaignRecoverySpec.hs)
  and the [review decision and result wake](../../shikigami-core/src/Shikigami/Agent/Approval/Workflow.hs).
  The check labels are `improve changed only README.md`, `tree is clean`
  and `branch exists`. The first two pass. The third fails on
  `missing-revision`. Approving both reviews leaves two overrides visible.
* Registration precedes the random token journal. The external ask precedes
  `notify`. The deadline is absent immediately after notification and armed
  at resolution. The one-shot decision and its wake commit together.
  The deadline is gone before child completion. The final checks count
  pending promises and approval timers separately from memory jobs.

## Controls and fault detection

The eight common controls cover approval, a passing `HEAD` probe with no
ask, two restarts in one run, decline, timeout, revocation, a missing
mutation receipt and a deliberately corrupted output ledger. The ordinary
suite also runs both sides of the first decision and the inline effect,
for 12 cases. The full suite adds the remaining pairs and four adverse
restarts after decline, before timeout propagation, before revoked
admission commits and before a lost mutation result commits.

The approved reference uses run `f6f5f063-ee70-56a1-a504-b2c42c7c9c25`.
Its two public review ids, sorted, are
`review_3aa4b458-fcd6-56ed-aa33-5a7095c7ea6e` and
`review_50a8e4f9-3b29-557b-87e7-822630b58191`. The comparison derives
each id from the expanded key, checks its one resolution and rejects a
second signal. Six launches settle eight children including the two
reviews. In each worktree the single commit above the admitted base
matches the settlement id and changes only the README. One automatic
learning matches the returned memory id. The parent journal is unchanged
on redelivery and public status agrees with the recorded verdict.

One logical output belongs to this run at ordinal zero. Loss after the
inline write or before the delivery journal yields two invocations and one
file. The same payload returns the original receipt. The ask ledger checks
the same retry behavior by review id. The negative control requires the
comparison to fail on a conflicting payload and on a second visible file.

Decline and timeout stop after the first repository with one commit and
no output. Revocation permits zero launches. An interrupted intent without
a launch remains `IntentWithoutLaunch`. A lost mutation receipt retains
`LauncherGoneWithoutResult` with one edit, no commit and no second launch.
Both uncertainties stop the run. The fixture does not authorize retries
of unproven mutations.

Early runs exposed two live deadlines after approval, an abandoned
allocation after an interrupted token journal, and two learning rows
after an interrupted record journal. The fixes retire the deadline and
unused allocation and reuse the session's automatic learning id.

## Standalone results on 2026-12-27 UTC

The final standalone matrix passed 180 of 180 at the campaign code in
`6bf0b0a4`. All 84 pairs ran, with zero failed or skipped cases. This
repeat included the learning count, Git id comparison and unchanged
terminal journal checks. The ordinary PostgreSQL suite with the added
repair accounting assertions at `cdba0815` passed 610 of 610.
