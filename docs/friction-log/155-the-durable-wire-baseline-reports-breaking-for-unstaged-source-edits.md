---
type: Friction Entry
title: "The durable-wire baseline reports BREAKING for unstaged source edits"
description: "just api-baseline runs a scaffold check that uses git diff --exit-code, so any unstaged edit under shikigami-core/src is reported as a breaking durable-wire change."
generated:
  by: "claude-code/claude-opus-5-6"
  at: "2026-12-22T23:59:10Z"
frictionId: FRIC-155
status: logged
impact: slowdown
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/154-run-multi-repository-playbook-campaigns-with-declared-gates-preflight-and-kept-artifacts.md"
workaround: "Stage the edits first, then run the baseline"
---
# The durable-wire baseline reports BREAKING for unstaged source edits

## Attempted

Running just api-baseline before committing a milestone

## Encountered

durable-wire BREAKING although no generated file changed

## Workaround

Stage the edits first, then run the baseline
