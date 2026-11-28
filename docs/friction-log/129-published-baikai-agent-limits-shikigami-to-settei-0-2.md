---
type: Friction Entry
title: "Published baikai-agent limits Shikigami to Settei 0.2"
description: "The installed launch command shares Settei with the application roles, so the published Baikai Agent bound blocks the unified Settei 0.3 solve."
generated:
  by: "codex-cli/gpt-6.2-sol"
  at: "2026-11-28T21:41:33Z"
frictionId: FRIC-129
status: logged
impact: blocked
kind: interface
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/baikai/packages/baikai-agent"
affectedVersion: "0.3.0.0"
plan: "docs/plans/140-qualify-the-released-keiro-pg-migrate-and-settei-cohort.md"
---
# Published baikai-agent limits Shikigami to Settei 0.2

## Attempted

cabal build all --dry-run --enable-tests with the verified Settei 0.3.0.0 cohort and the existing Baikai Agent pin.

## Encountered

Cabal rejected 0.2.0.4. Hackage and the upstream tag identify 0.3.0.0 as the latest release, and both releases require settei, settei-env, settei-kdl and settei-optparse-applicative ^>=0.2.

```text
rejecting: baikai-agent-0.2.0.4 (conflict: settei==0.3.0.0, baikai-agent => settei^>=0.2)
```
