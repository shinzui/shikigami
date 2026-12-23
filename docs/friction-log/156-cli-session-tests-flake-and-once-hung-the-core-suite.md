---
type: Friction Entry
title: "CLI session tests flake and once hung the core suite"
description: "shikigami-core-test's cli session group failed in unchanged code in two of about 25 runs and hung once, so a green core run needed repeats."
generated:
  by: "claude-code/claude-opus-5-6"
  at: "2026-12-23T00:29:05Z"
frictionId: FRIC-156
status: logged
impact: slowdown
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/154-run-multi-repository-playbook-campaigns-with-declared-gates-preflight-and-kept-artifacts.md"
workaround: "repeated the suite"
---
# CLI session tests flake and once hung the core suite

## Attempted

running shikigami-core-test as the M5 check

## Encountered

the idle-session case failed once and hung once with no thread in waitpid; repeating only the cli session group, six copies at a time, failed one other case in 18 runs

```text
the idle case waits for liveSessions to be empty, but endSession in CliSession/Bridge.hs removes the session before it emits SessionEnded, so the last event can be missing; its timeout also wraps try @SomeException, which can swallow the timeout
```

## Workaround

repeated the suite
