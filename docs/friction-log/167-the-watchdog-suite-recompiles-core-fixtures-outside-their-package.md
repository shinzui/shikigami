---
type: Friction Entry
title: "The watchdog suite recompiles core fixtures outside their package"
description: "A private owner test dependency broke a pack build and required moving fixture compilation into the core package."
generated:
  by: "codex-cli/gpt-6.3-astra"
  at: "2026-12-28T21:18:56Z"
frictionId: FRIC-167
status: "resolved"
impact: detour
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/172-list-and-resolve-pending-agent-approvals-under-operator-authority.md"
workaround: "Compile the shared PostgreSQL fixtures in the core package. Depend on the fixture library from the watchdog test suite."
resolution: "Core compiles its PostgreSQL fixtures in a test-only library. Register the conversation fixture and admit the synthetic parent before spawning."
amended:
  - by: "codex-cli/gpt-6.3-astra"
    at: "2026-12-28T21:27:49Z"
    change: "All 115 watchdog tests pass without exposing private approval or cancellation writers to packs."
---
# The watchdog suite recompiles core fixtures outside their package

## Attempted

Ran cabal test flow-pack-watchdog-test after adding PostgreSQL approval and cancellation cases to the owning workflow specs.

## Encountered

The watchdog suite compiled the entire shared spec from a relative source directory. That build lacks the core test suite's private dependencies even when the pack needs only fixture helpers.

```text
Could not load module ‘Shikigami.Approval.Review’. It is a member of the hidden package ‘shikigami-core-0.1.0.0:internal’.
```

## Workaround

Compile the shared PostgreSQL fixtures in the core package. Depend on the fixture library from the watchdog test suite.
