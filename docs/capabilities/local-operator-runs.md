---
type: "Capability"
title: "Local operator runs and repository grants"
description: "Run and schedule a declared agent in a checkout under a reusable repository-specific grant."
capabilityId: "CAP-33"
provider: "mori://shinzui/shikigami"
status: "shipped"
stability: "experimental"
since: "unreleased"
packages: ["shikigami-agent", "shikigami-core"]
interface: ["shikigami local", "schema/Routine.dhall", "schema/LocalOperator.dhall"]
tags: ["local-operator", "routine"]
generated:
  by: process:codex
  at: "2026-12-28T23:15:00Z"
requires: ["CAP-1", "CAP-7"]
evidence:
  - kind: test
    resource: "shikigami-core/test/Shikigami/AgentRun/WatchSpec.hs"
    proves: "Stale snapshots, resync, expiring review hints and terminal observations."
  - kind: test
    resource: "shikigami-agent/test/Shikigami/Agent/FrontDoorSpec.hs"
    proves: "Run and conversation usage reporting through the command line."
  - kind: test
    resource: "shikigami-core/test/Shikigami/LocalOperatorSpec.hs"
    proves: "Grant reuse, placement, digest changes and unattended refusal."
  - kind: test
    resource: "shikigami-agent/test/Shikigami/Agent/RoutineSpec.hs"
    proves: "Scaffolding a manual Skill or scheduled coding agent."
  - kind: test
    resource: "shikigami-core/test/Shikigami/OutputsSpec.hs"
    proves: "Composition defaults, private idempotent local reports and local inbox requests."
---

# Local operator runs and repository grants

## Provides

The local operator grants a declaration digest access to a particular repository. The grant records the approved capabilities, budget and workspace placement. A manual run and the local scheduler reuse it. The default placement for edits is a separate Git worktree. An explicit in-place grant uses a clean checkout and a run lock.

## Adopt

Use `shikigami local new NAME` and `shikigami local run NAME` from a checkout. Use `grants add` to approve a repository before an unattended run, `up` to run approved schedules and `runs list` to find the report. See [routine agents](../user/routine-agents.md) and [local grants](../user/local-operator.md).

Use `shikigami local runs explain RUN-ID` for a snapshot and `runs watch RUN-ID --json`
for live dependencies. [Usage reports](../user/local-operator.md#inspect-model-usage)
page through attempts for a run or conversation and distinguish measured
totals from missing observations.

Requires [CAP-1](typed-agent-declarations.md), [CAP-7](exact-action-authorization.md).

## Evidence

- [WatchSpec](../../shikigami-core/test/Shikigami/AgentRun/WatchSpec.hs) checks stale views, action expiry and recovery.
- [FrontDoorSpec](../../shikigami-agent/test/Shikigami/Agent/FrontDoorSpec.hs) exercises both usage commands.
- [LocalOperatorSpec.hs](../../shikigami-core/test/Shikigami/LocalOperatorSpec.hs) covers grant reuse, placement, digest changes and unattended refusal.
- [RoutineSpec.hs](../../shikigami-agent/test/Shikigami/Agent/RoutineSpec.hs) covers scaffolding a manual Skill or scheduled coding agent.
- [OutputsSpec.hs](../../shikigami-core/test/Shikigami/OutputsSpec.hs) checks the default destination, private report and local inbox.

## Limits

Durable runs need a migrated PostgreSQL database. A changed declaration or a different repository needs its own grant. Local processes act with the operator’s host identity.
