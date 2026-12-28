---
type: Friction Entry
title: "Desktop Chrome intermittently stalls before the loopback login"
description: "The stock macOS browser sometimes stayed alive without contacting the gateway, wasting the entire startup deadline."
generated:
  by: "codex-cli/gpt-6.3-astra"
  at: "2026-12-28T22:50:01Z"
frictionId: FRIC-169
status: "accepted"
impact: detour
kind: environment
origin: "mori://shinzui/shikigami"
affects: "mori://google/chrome"
affectedVersion: "159.0.8154.113"
plan: "docs/plans/173-qualify-the-shikigami-ui-contract-and-production-operating-limits.md"
workaround: "Set CHROME to the installed Chrome for Testing headless shell. Version 161.0.8219.4 completed login, batch, snapshot and cross-origin refusal."
resolution: "Use the standalone Chrome for Testing headless executable for the recorded macOS profile. Keep login and transport assertions mandatory."
amended:
  - by: "codex-cli/gpt-6.3-astra"
    at: "2026-12-28T22:50:21Z"
    change: "Two consecutive probes completed using the same profile isolation and network checks."
---
# Desktop Chrome intermittently stalls before the loopback login

## Attempted

Run the headless login, Origin, cookie and WebSocket probe with an isolated Chrome profile.

## Encountered

The desktop process continued running for 45 seconds. The gateway observed no login GET, even with background throttling and the proxy disabled.

```text
CVDisplayLinkCreateWithCGDisplay failed. CVReturn: -6670. The error appeared during the stall. Its causal role is unknown.
```

## Workaround

Set CHROME to the installed Chrome for Testing headless shell. Version 161.0.8219.4 completed login, batch, snapshot and cross-origin refusal.
