---
type: Friction Entry
title: "baikai-mcp 0.1.0.0 does not build against crypton 1.1"
description: "The released baikai-mcp bounds crypton <1.1 and takes Data.ByteArray from memory, so it cannot join a cohort whose TLS stack pins crypton 1.1.5 (ByteArray from ram); C7 could not select it."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-01T06:36:00Z"
frictionId: FRIC-133
status: "resolved"
impact: blocked
kind: interface
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/baikai/packages/baikai-mcp"
plan: "docs/plans/142-run-approved-remote-mcp-tools-through-the-existing-declared-tool-provider.md"
workaround: "Developed against a scratch copy of the 0.1.0.0 archive using crypton 1.1 and ram via an ignored cabal.project.local; the producer prepared 0.1.0.1 with an automatic crypton-ram flag"
resolution: "baikai-mcp 0.1.0.1 adds an automatic crypton-ram flag; Shikigami selects it with crypton 1.1.5 and ram, and no override or patched copy remains (c5329050)."
amended:
  - by: "claude-code/claude-opus-5-5"
    at: "2026-12-01T10:10:15Z"
    change: "Resolved by the producer's 0.1.0.1 release, adopted in plan 142's cohort."
---
# baikai-mcp 0.1.0.0 does not build against crypton 1.1

## Attempted

Solve and build Shikigami with baikai-mcp 0.1.0.0 and shikumi-tools 0.5.0.0 at index-state 2026-12-01T06:12:21Z

## Encountered

The solver rejected crypton 1.1.5; with allow-newer the build failed in Baikai.Mcp.Auth.pkceChallenge

```text
src/Baikai/Mcp/Auth.hs:641:57: No instance for 'BA.ByteArrayAccess (crypton-1.1.5:Crypto.Hash.Types.Digest SHA256)' arising from a use of 'BA.convert'
```

## Workaround

Developed against a scratch copy of the 0.1.0.0 archive using crypton 1.1 and ram via an ignored cabal.project.local; the producer prepared 0.1.0.1 with an automatic crypton-ram flag
