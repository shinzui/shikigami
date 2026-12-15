---
type: Friction Entry
title: "Disposable macOS PostgreSQL trial stalled over loopback TCP"
description: "A local routine stalled before admission and a retry reported a macOS TCP connection error against the task-owned PostgreSQL cluster."
generated:
  by: "codex-cli/gpt-6.2-sol"
  at: "2026-12-15T04:17:25Z"
frictionId: FRIC-146
status: "accepted"
impact: detour
kind: environment
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami/packages/shikigami-agent"
plan: "docs/plans/31-deployable-service-stack-process-compose-packaging-and-configuration.md"
workaround: "Use the same disposable PostgreSQL cluster through its private Unix socket for the standalone trial."
resolution: "Use the disposable cluster's Unix socket on this host. The scheduled run and recovery work through that connection."
amended:
  - by: "codex-cli/gpt-6.2-sol"
    at: "2026-12-15T04:18:08Z"
    change: "Retain the socket workaround for native standalone qualification."
---
# Disposable macOS PostgreSQL trial stalled over loopback TCP

## Attempted

Run shikigami-local up and shikigami-local run against the disposable loopback PostgreSQL instance.

## Encountered

The first run stalled after printing the flow registry and the retry failed during migration verification with Can't assign requested address.

## Workaround

Use the same disposable PostgreSQL cluster through its private Unix socket for the standalone trial.
