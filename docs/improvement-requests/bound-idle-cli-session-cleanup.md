---
type: Improvement Request
title: "Bound idle CLI session cleanup in the core suite"
description: "Make the idle session test reliably observe cleanup or fail within a deadline so unattended verification can finish."
status: in-progress
origin: mori://shinzui/shikigami
timestamp: "2026-12-27T16:38:58Z"
requestId: IR-33
generated:
  by: codex-cli/gpt-6.3-astra
  at: "2026-12-27T16:38:58Z"
acceptanceCriteria:
  - id: AC-1
    statement: "The idle case observes one idle end event, reaped child and removed session directory before it passes."
    verification: "Repeat the CLI session group with varied scheduling, then run the serial core suite. Every run must finish without manual process cleanup."
  - id: AC-2
    statement: "A stalled cleanup reports a bounded failure with the pending step identified."
    verification: "Hold cleanup at a test barrier and verify that the harness reports a timeout, releases its child and continues to the next case."
reviews: []
links:
  - mori://shinzui/shikigami/okf/friction-log/concepts/FRIC-156
  - mori://shinzui/shikigami/okf/friction-log/concepts/FRIC-162
  - mori://shinzui/shikigami/okf/friction-log/concepts/FRIC-163
---
# Bound idle CLI session cleanup in the core suite

During both children of [MasterPlan 29](../masterplans/29-subscribe-to-live-agent-task-graphs.md)
the serial core suite stalled at the idle case in
`shikigami-core/test/Shikigami/CliSessionSpec.hs`. A defunct child remained under
the test executable. The same case can pass on retry. FRIC-156 reports an earlier
occurrence and possible ordering issues.

```bash
cabal test shikigami-core-test --test-show-details=direct --test-options='--num-threads=1'
```

Determine which cleanup steps can still be pending when the session leaves the
live set. Make the test wait for the events and resource release it asserts, keep
cancellation effective and bound the wait. Preserve the idle deadline and all
cleanup assertions.

## Progress

On 2026-12-27 the test observed an empty live set while the event list still
ended at the first turn. It now waits for the idle end event under its existing
five-second bound, then checks the live set, exact events and directory cleanup.
Three consecutive runs of the CLI session group passed. The separate fault
injection and proof of child reaping remain open.

Audit note (2027-01-01): that wait landed in commit `0ae9347e` as a direct fix during
[plan 166](../plans/166-serve-live-task-graphs-on-the-authenticated-inspection-listener.md),
which does not own this request. No plan does. The idle case still does not assert that
the child was reaped, and no test holds cleanup at a barrier, so both criteria stay open.
