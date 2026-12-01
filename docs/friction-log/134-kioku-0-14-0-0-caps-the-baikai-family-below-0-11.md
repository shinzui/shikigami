---
type: Friction Entry
title: "Kioku 0.14.0.0 caps the Baikai family below 0.11"
description: "kioku-core 0.14.0.0 bounds baikai ^>=0.10.1.0, baikai-claude/openai ^>=0.7.3.0 and baikai-effectful ^>=0.4.0.5, so no consumer that also links Kioku can select baikai 0.11, which baikai-mcp requires."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-01T06:36:03Z"
frictionId: FRIC-134
status: logged
impact: detour
kind: interface
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/kioku/packages/kioku-core"
plan: "docs/plans/142-run-approved-remote-mcp-tools-through-the-existing-declared-tool-provider.md"
workaround: "Scoped allow-newer for kioku-core on baikai, baikai-claude, baikai-openai and baikai-effectful; kioku-core 0.14.0.0 compiles unchanged against baikai 0.11"
---
# Kioku 0.14.0.0 caps the Baikai family below 0.11

## Attempted

Advance Shikigami's cohort to baikai 0.11 for baikai-mcp

## Encountered

The solver rejected kioku-core-0.14.0.0 (conflict: baikai==0.11.0.0, kioku-core => baikai^>=0.10.1.0)

```text
[__3] rejecting: kioku-core-0.14.0.0 (conflict: baikai==0.11.0.0, kioku-core => baikai^>=0.10.1.0)
```

## Workaround

Scoped allow-newer for kioku-core on baikai, baikai-claude, baikai-openai and baikai-effectful; kioku-core 0.14.0.0 compiles unchanged against baikai 0.11
