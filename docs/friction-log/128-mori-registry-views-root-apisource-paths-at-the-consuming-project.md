---
type: Friction Entry
title: "Mori registry views root apiSource paths at the consuming project"
description: "The registered package returned its provider-relative schema path with the consuming checkout prefixed, so a second scan initially failed to recognize the verified client."
generated:
  by: "codex-cli/gpt-6.2-sol"
  at: "2026-11-28T20:12:39Z"
frictionId: FRIC-128
status: "accepted"
impact: detour
kind: interface
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/mori"
plan: "docs/plans/139-generate-missing-kikan-openapi-typescript-clients-unattended-and-qualify-shikigami-recovery.md"
workaround: "Normalize absolute paths under their registered consuming checkout before comparing the provider-relative input."
resolution: "The campaign normalizes registry paths under the registered consumer checkout before comparison."
amended:
  - by: "codex-cli/gpt-6.2-sol"
    at: "2026-11-28T20:23:19Z"
    change: "Qualify both the embedded-package skip and the second scan with the installed Mori release."
---
# Mori registry views root apiSource paths at the consuming project

## Attempted

Compare apiSource.specPath from mori registry show with the provider's tracked schema path.

## Encountered

The local descriptor returned docs/api/openapi.json, while the registry view returned an absolute path under the consumer checkout.

## Workaround

Normalize absolute paths under their registered consuming checkout before comparing the provider-relative input.
