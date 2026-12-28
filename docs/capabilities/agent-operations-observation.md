---
type: Capability
title: Scoped agent operations
description: Discover admitted runs, follow live dependencies and inspect retained evidence, usage, shared budgets and attention within operator grants.
capabilityId: CAP-41
provider: mori://shinzui/shikigami
status: shipped
stability: experimental
since: unreleased
packages: [shikigami-core, shikigami-server]
interface: ["GET /v1/shikigami/ops/capabilities", "GET /v1/shikigami/ops/runs", "/v1/shikigami/ops/ws"]
tags: [operations, observation, usage]
generated:
  by: process:codex
  at: "2026-12-28T23:15:00Z"
requires: [CAP-17]
evidence:
  - kind: guide
    resource: contracts/operations/v1/README.md
    proves: Discovery, selection rules, coverage, resource grants and socket recovery.
  - kind: test
    resource: shikigami-server/test/Shikigami/OperationsFleetSpec.hs
    proves: Scoped listing, hidden batch members, filtering, overview and cursor isolation.
  - kind: test
    resource: shikigami-server/test/Shikigami/OperationsTraceSpec.hs
    proves: Delegation and wait distinctions, frozen activity pages, redaction and gaps.
  - kind: test
    resource: shikigami-server/test/Shikigami/OperationsAttentionSpec.hs
    proves: Bounded advisory sources and stale provider coverage.
  - kind: guide
    resource: docs/evidence/operations/README.md
    proves: Recorded gateway, subscription load and recovery trials and their deployment limits.
---

# Scoped agent operations

## Provides

The server exposes an authorized agent directory, fleet, overview and
run details. Current graphs and relationships show dependencies. Timelines
and evidence pages show retained activity. Read-only subscriptions cover
graphs, fleet, overview, relations, usage, resources, attention and approvals
when the corresponding grants and providers are available.

Run usage covers one assignment. Shared capacity and [root balances](root-resource-accounting.md)
require additional unrestricted grants. Compare reserved and settled amounts
with the finite limit. Held unknown amounts already overlap reservations.
Refresh usage after terminal status for late settlement.

## Adopt

Enable the server's [CAP-17 inspection listener](worker-operations-and-telemetry.md)
with a private operations policy and reads enabled. Keep writes off for
observation. Follow [agent operations](../user/agent-operations.md) to
check the deployment and version, discover an opaque run reference and
open a graph. Use the [HTTP schema](../../contracts/operations/v1/openapi.json)
and [socket schema](../../contracts/operations/v1/socket.schema.json) for
client integration.

## Evidence

- The [contract guide](../../contracts/operations/v1/README.md) defines grants, page limits and subscription recovery.
- [OperationsFleetSpec](../../shikigami-server/test/Shikigami/OperationsFleetSpec.hs) checks isolated selections and missing references.
- [OperationsTraceSpec](../../shikigami-server/test/Shikigami/OperationsTraceSpec.hs) checks current waits against retained relationships and history.
- [OperationsAttentionSpec](../../shikigami-server/test/Shikigami/OperationsAttentionSpec.hs) checks coverage when an optional source times out.
- The [stock trials](../evidence/operations/README.md) record gateway behavior, load and recovery.

## Limits

Results are bounded by retention, grants and scan limits. The fleet can
include the operator's own pending HTTP receipts. Other triggers may only
appear after admission. A partial page cannot establish absence. A socket
gap requires a new snapshot. An alert grants no [supervision authority](reviewed-agent-supervision.md).
The API ships without a browser application. Single-server trials do not
establish capacity for a managed deployment.
