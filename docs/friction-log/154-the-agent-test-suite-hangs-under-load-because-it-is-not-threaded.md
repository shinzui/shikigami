---
type: Friction Entry
title: "The agent test suite hangs under load because it is not threaded"
description: "shikigami-agent-test ran without the threaded runtime, so one case's waitForProcess could block the thread that closes another process's input, and the suite hung for minutes."
generated:
  by: "claude-code/claude-opus-5-6"
  at: "2026-12-22T23:59:09Z"
frictionId: FRIC-154
status: "resolved"
impact: detour
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/154-run-multi-repository-playbook-campaigns-with-declared-gates-preflight-and-kept-artifacts.md"
workaround: "Linked the suite with -threaded; nine repeated runs under load passed"
resolution: "shikigami-agent-test links -threaded since 890d3407; nine repeated loaded runs passed"
amended:
  - by: "claude-code/claude-opus-5-6"
    at: "2026-12-23T01:04:23Z"
    change: "Status set to resolved."
---
# The agent test suite hangs under load because it is not threaded

## Attempted

Running the agent suite beside the core and PostgreSQL suites

## Encountered

The foreground launch case never ended; the suite held the write end of its fake vendor's stdin (the symptom FRIC-75 attributes to an inherited pipe)

## Workaround

Linked the suite with -threaded; nine repeated runs under load passed
