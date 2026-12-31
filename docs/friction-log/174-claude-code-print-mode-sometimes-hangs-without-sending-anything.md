---
type: Friction Entry
title: "Claude Code print mode sometimes hangs without sending anything"
description: "A claude -p session sometimes sends no event at all and never ends, so the turn that waits for it is late by the whole silence bound."
generated:
  by: "claude-code/claude-opus-5-6"
  at: "2026-12-31T05:14:03Z"
frictionId: FRIC-174
status: logged
impact: slowdown
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "https://github.com/anthropics/claude-code"
affectedVersion: "2.1.358"
plan: "docs/plans/183-run-queued-agents-on-the-operator-s-claude-code-or-codex-login.md"
workaround: "The bridge ends a session that has sent nothing for half a turn and starts the turn once more. Lowering behavior.options.timeout_ms shortens the wait."
tags:
  - "cli-session"
---
# Claude Code print mode sometimes hangs without sending anything

## Attempted

Answering conversation turns with claude -p --output-format stream-json through the CLI session bridge, during the live run of plan 183.

## Encountered

Of 7 Claude Code sessions, one sent nothing for 135 seconds and another nothing for 81 seconds until the worker was stopped. In both cases the next session for the same turn answered in 5 to 6 seconds. In plan 178's run, 2 of 13 calls hung. The second process had used 0.35 seconds of processor time and held open connections. The cause is not known. Three Codex sessions did not hang.

## Workaround

The bridge ends a session that has sent nothing for half a turn and starts the turn once more. Lowering behavior.options.timeout_ms shortens the wait.
