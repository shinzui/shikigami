---
type: "Capability"
title: "Principal lifecycle and continuity"
description: "Gate runs on a validated, freshness-bounded directory snapshot, read from a file or from Meibo, and preserve principal-based memory and grants across presentation renames."
capabilityId: "CAP-6"
provider: "mori://shinzui/shikigami"
status: "shipped"
stability: "experimental"
since: "unreleased"
packages: ["shikigami-core", "shikigami-server", "kikan-shikigami-binding"]
interface: ["Shikigami.Directory", "Shikigami.Agent.Principal", "Kikan.Shikigami.Binding.Directory", "shikigami admin agents list", "shikigami admin agents sync", "shikigami admin directory check"]
tags: ["principal-lifecycle-and-continuity"]
generated:
  by: "process:shikigami-capabilities-bootstrap"
  at: "2026-12-19T12:00:00Z"
requires: ["CAP-1"]
evidence:
  - kind: test
    resource: "shikigami-core/test/Shikigami/DirectorySpec.hs"
    proves: "Fail-closed initial snapshots, pause/reactivation, identity matching, retention of the last valid refresh, stale-snapshot refusal, and registered-source startup."
  - kind: test
    resource: "packs/kikan-shikigami-binding/test/Kikan/Shikigami/Binding/DirectorySpec.hs"
    proves: "The Meibo source follows every page, keeps only agents, never publishes a partial listing, reuses and renews its meibo:read token, and denies new work once its snapshot is stale."
  - kind: test
    resource: "shikigami-server/test/Shikigami/Server/AgentsSpec.hs"
    proves: "Joined fleet inspection and explicit, conflict-aware rename alias reconciliation."
  - kind: test
    resource: "shikigami-core/test-postgres/Shikigami/AgentWorkflowSpec.hs"
    proves: "Principal-scoped recall and grants survive storage reopening and presentation rename."
---

# Principal lifecycle and continuity

## Provides

A configured directory admits active principals, skips paused or deactivated agents, rejects unknown identities, and refuses invalid initial snapshots. Refresh keeps the last valid snapshot on invalid input, and a snapshot older than `directory.max_snapshot_age_seconds` admits no new work ([ADR-0142](../adr/0142-a-directory-snapshot-admits-work-only-within-its-freshness-bound-and-a-live-source-is-a-binding.md)). In the Kikan distribution, `directory.mode=meibo` refreshes the snapshot from Meibo's HTTP API with a Shōmei `meibo:read` service token, with a one-minute default bound. `shikigami admin directory check` prints the loaded snapshot and one admission decision, and `--watch` prints each change. Operator commands report declaration/principal joins and reconcile explicit aliases without creating replacement principals or granting new authority.

## Adopt

Configure the file-backed directory snapshot, or Meibo through the Kikan distribution, and declared principal identity; see [configuration](../operations/configuration.md). Use [operator commands](../operations/operator-cli.md) to check admission, inspect joins and reconcile existing persisted state.

Builds on [CAP-1: Typed agent declarations](typed-agent-declarations.md).

## Evidence

- [DirectorySpec.hs](../../shikigami-core/test/Shikigami/DirectorySpec.hs): Fail-closed initial snapshots, pause/reactivation, identity matching, retention of the last valid refresh, stale-snapshot refusal, and registered-source startup.
- [Binding DirectorySpec.hs](../../packs/kikan-shikigami-binding/test/Kikan/Shikigami/Binding/DirectorySpec.hs): The Meibo source follows every page, keeps only agents, never publishes a partial listing, reuses and renews its `meibo:read` token, and denies new work once its snapshot is stale.
- [AgentsSpec.hs](../../shikigami-server/test/Shikigami/Server/AgentsSpec.hs): Joined fleet inspection and explicit, conflict-aware rename alias reconciliation.
- [AgentWorkflowSpec.hs](../../shikigami-core/test-postgres/Shikigami/AgentWorkflowSpec.hs): Principal-scoped recall and grants survive storage reopening and presentation rename.

## Limits

The Meibo source polls complete listings; it does not consume Meibo's change events, so a pause takes effect at the next successful refresh, and a Meibo outage longer than the bound stops new work for every configured agent. Only executables composed with the Kikan binding can select it; the machine relay cannot. It has been read against the Labs pilot directory; the pause and reactivation proof there is an operator step of `mori://tan/tan-ng-labs/plans/27-deploy-meibo-as-the-labs-directory`. Directory-disabled mode deliberately uses compatibility identity. Conversation indexing retains a name-keyed compatibility scope. Automatic directory ownership routing and unrestricted alias inference are not provided.

The available implementation is unreleased. No Shikigami release tags or published releases were present when this catalog was authored; the Cabal package version alone does not establish a released compatibility promise.
