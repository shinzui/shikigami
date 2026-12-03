---
type: Friction Entry
title: "The Linux machine fixture hid its failures, so each diagnosis cost a runtime rebuild"
description: "tests/workspace/prototype printed only IO errors and discarded host events, so three successive machine-case failures (a refused edit, a lost receipt, an exception) each needed another hour-long runtime rebuild to name."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-03T07:30:13Z"
frictionId: FRIC-144
status: "resolved"
impact: detour
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/121-host-workspace-operations-on-the-machine-with-local-deadlines-and-retained-receipts.md"
workaround: "The fixture now prints the outcome it got, the type of an unexpected exception, host events, handler log lines and fatal errors (commits e140c31c, c5698a8f, 03028090)"
resolution: "The fixture prints the outcome it got, an unexpected exception's type, a settled command's exit status, host events, handler log lines and fatal errors."
amended:
  - by: "claude-code/claude-opus-5-5"
    at: "2026-12-03T09:29:23Z"
    change: "Resolved within plan 121: the next machine-case failures (cancellation, reboot) were each named on their first run."
---
# The Linux machine fixture hid its failures, so each diagnosis cost a runtime rebuild

## Attempted

Qualifying plan 121's contained backend with run-apple.sh --machine

## Encountered

FAIL lines with no cause: 'the edit was not applied', a bare 'FAIL workspace Linux fixture', and 'no receipt for a command'

## Workaround

The fixture now prints the outcome it got, the type of an unexpected exception, host events, handler log lines and fatal errors (commits e140c31c, c5698a8f, 03028090)
