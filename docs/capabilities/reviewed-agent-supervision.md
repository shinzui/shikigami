---
type: Capability
title: Reviewed agent supervision
description: Decide pending reviews, stop root admissions, cancel a verified run tree or control an eligible worker with attributed, recoverable receipts.
capabilityId: CAP-42
provider: mori://shinzui/shikigami
status: shipped
stability: experimental
since: unreleased
packages: [shikigami-core, shikigami-server, shikigami-migrations]
interface: ["shikigami admin publish-root-grants", "POST /v1/shikigami/ops/commands/preview", "POST /v1/shikigami/ops/commands", "GET /v1/shikigami/ops/commands/{id}", "GET /v1/shikigami/ops/audit"]
tags: [operations, approvals, supervision, recovery]
generated:
  by: process:codex
  at: "2026-12-28T23:15:00Z"
requires: [CAP-41, CAP-19]
evidence:
  - kind: test
    resource: shikigami-server/test/Shikigami/OperationsControlSpec.hs
    proves: Policy publication, confirmation of a root stop and receipt recovery after restart.
  - kind: test
    resource: shikigami-server/test/Shikigami/OperationsApprovalsSpec.hs
    proves: Revocation, competing decisions and ordered tree cancellation receipts.
  - kind: module
    resource: shikigami-core/inspection/Shikigami/Inspection/Operations/Worker.hs
    proves: Idle session and retained transfer checks against the reviewed revision and owner epoch.
  - kind: test
    resource: shikigami-server/test/Shikigami/OperationsHistorySpec.hs
    proves: Personal receipt and audit access boundaries with selection invalidation.
  - kind: guide
    resource: docs/operations/shikigami-ui.md
    proves: Deployment prerequisites, policy rollout, stock operating limits and rollback.
---

# Reviewed agent supervision

## Provides

An authorized operator can preview the scope and consequence of one
command, confirm it with a reason and idempotency key, and recover the
decision by operation reference. Personal receipt history and redacted
cross-operator audit are separately granted.

- Approve or reject a pending [human wait](durable-human-approval.md).
  The answer competes with other reviewers, the local resolver and timeout.
- Stop new admissions to an assigned [resource root](root-resource-accounting.md).
  Previously accepted work can settle.
- Cancel a verified tree parent first. Each target records cancellation
  or prior completion. The root stays open.
- Close an idle [worker session](continuing-worker-primitives.md) without queued
  work or continue a retained handoff through its configured owner.

## Adopt

Apply [CAP-19 migrations](database-migrations-and-bootstrap.md) through
0067. Start with [CAP-41 observation](agent-operations-observation.md).
Stage a new policy and [publish grants](../user/cli.md#publishing-operations-grants)
before switching hosts. Commands require explicit mutations, an allowed
Origin, unrestricted run read, command submit and receipt read permissions,
plus the corresponding review or exact target grants. Check the inbox or
run detail for eligible actions. Follow the [confirmation and recovery steps](../user/agent-operations.md#confirm-and-recover-a-command).

## Evidence

- [OperationsControlSpec](../../shikigami-server/test/Shikigami/OperationsControlSpec.hs) exercises publication, root stops and retained receipts.
- [OperationsApprovalsSpec](../../shikigami-server/test/Shikigami/OperationsApprovalsSpec.hs) races reviewers and checks per-target cancellation results.
- [Worker](../../shikigami-core/inspection/Shikigami/Inspection/Operations/Worker.hs) checks assignment state and transfer identity before dispatch.
- [OperationsHistorySpec](../../shikigami-server/test/Shikigami/OperationsHistorySpec.hs) checks receipt and audit isolation.
- The [operator guide](../operations/shikigami-ui.md) documents the tested stock configuration and recovery procedure.

## Limits

Writes default to disabled. A changed tree or owner requires fresh review.
Unbound legacy waits require their original resolver. The API has no general
pause, resume or retry. Receipt reads never execute commands. An authorized
identical resubmission can advance unfinished cancellation. A final receipt
cannot prove that an external effect stopped or a protected output arrived.
The stock trial excludes remote workspace control and managed rollout.
