---
type: Friction Entry
title: "Seihou validates an explicit empty optional team as a team name"
description: "The campaign could not clear an inherited team setting with an empty CLI override because the optional value was validated as a nonempty team slug."
generated:
  by: "codex-cli/gpt-6.2-sol"
  at: "2026-11-28T20:09:23Z"
frictionId: FRIC-127
status: "accepted"
impact: detour
kind: interface
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/seihou-modules/templates/openapi-typescript-client-dir"
plan: "docs/plans/139-generate-missing-kikan-openapi-typescript-clients-unattended-and-qualify-shikigami-recovery.md"
workaround: "Run the campaign with its own Seihou config directory and omit the optional team input."
resolution: "The campaign uses a dedicated Seihou configuration with optional team input unset."
amended:
  - by: "codex-cli/gpt-6.2-sol"
    at: "2026-11-28T20:23:18Z"
    change: "Keep Seihou's optional team default in the dedicated campaign configuration."
---
# Seihou validates an explicit empty optional team as a team name

## Attempted

Run the Kikan recipe with --var git.githubTeam= in a disposable sweep.

## Encountered

Seihou stopped before generating the target because the empty value did not match the git.githubTeam validation.

```text
validation failed for git.githubTeam: from --var: value does not match pattern: [A-Za-z0-9._-]+
```

## Workaround

Run the campaign with its own Seihou config directory and omit the optional team input.
