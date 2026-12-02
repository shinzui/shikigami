---
type: Friction Entry
title: "api-baseline reports durable-wire BREAKING for any uncommitted source edit"
description: "just keiro-scaffold checks freshness with git diff over all of shikigami-core/src, so any uncommitted edit there makes keiro-gate fail and api-baseline label the stable durable-wire surface BREAKING, though no workflow body changed."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-02T08:42:17Z"
frictionId: FRIC-140
status: logged
impact: detour
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/144-run-claude-code-and-codex-as-governed-skill-model-providers-through-a-per-run-mcp-bridge.md"
workaround: "confirmed the regeneration changed no file, then ran the gate again after committing"
---
# api-baseline reports durable-wire BREAKING for any uncommitted source edit

## Attempted

running just api-baseline before committing Milestone 3's config and provider changes

## Encountered

durable-wire (stable): BREAKING, from keiro-scaffold: the committed generated layer is out of date, with the diff showing only my hand edit to Decision/ModelCatalog.hs

```text
keiro-scaffold: the committed generated layer is out of date; commit the regeneration
```

## Workaround

confirmed the regeneration changed no file, then ran the gate again after committing
