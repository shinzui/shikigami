---
id: 23
slug: upgrade-keiro-pg-migrate-and-settei-and-expose-shikigami-operations-to-keiro-ui
title: "Upgrade Keiro, pg-migrate and Settei and expose Shikigami operations to Keiro UI"
kind: master-plan
created_at: 2026-11-28T20:16:08Z
intention: "intention_01m8hwr35aemgrffz6c2r14k3f"
provenance:
  created_by:
    model: "gpt-6.2-astra"
    harness: "codex-cli"
    at: 2026-11-28T20:16:08Z
  revisions:
    - model: "gpt-6.2-sol"
      harness: "codex-cli"
      at: 2026-11-28T21:39:16Z
      mode: "implement"
      note: "Coordinate release qualification and ops integration"
---

# Upgrade Keiro, pg-migrate and Settei and expose Shikigami operations to Keiro UI

This MasterPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.

## Vision & Scope

An operator can migrate an existing Shikigami database, start the server and workers on the released Keiro stack, and select Shikigami in Keiro UI to inspect its service map, aggregate instances and worker health. The service continues to enforce its own inspection permissions through the browser route.

On 2026-11-28, Hackage and upstream tags agreed on Keiro **0.26.0.0** (from **0.22.0.0**), Settei **0.3.0.0** (from **0.2.0.0**) and pg-migrate **1.2.0.0** (already pinned). Recheck at implementation. The scope includes compatible runtime dependencies, the composed schema, configuration diagnostics, package assets and the browser-facing ops contract. A live production rollout and a change to who may read protected data require separate authority.

## Decomposition Strategy

One child owns the dependency solve, source adaptations and migration rehearsal. Keiro, its DSL compiler, the migration runner and the packages that load service configuration ship in the same role builds. Splitting version edits across plans would yield intermediate locks that nobody had qualified. The second child runs the ops blueprint on that accepted runtime and proves the new behavior from the browser.

The migration CLI keeps its dedicated database setting, and deployment roles share one frozen Cabal source closure. The v1 baseline now governs compatibility, including durable data. Administrative inspection has its own listener, credentials, bounded pools and display policy. Keiro owns the topology format and byte-level freshness check. [Migration CLI](../adr/0032-the-migration-cli-keeps-a-dedicated-configuration-boundary.md) · [Deployment builds](../adr/0039-deployment-roles-share-a-frozen-cabal-source-closure.md) · [Inspection](../adr/0071-first-release-inspection-is-an-isolated-administrative-runtime.md) · [v1 baseline](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md) · [Upstream topology decision](mori://shinzui/keiro/okf/adrs/concepts/ADR-62).

## Exec-Plan Registry

| # | Title | Path | Hard deps | Soft deps | Status |
|---|---|---|---|---|---|
| 140 | Qualify the released Keiro, pg-migrate and Settei cohort | [140-qualify-the-released-keiro-pg-migrate-and-settei-cohort.md](../plans/140-qualify-the-released-keiro-pg-migrate-and-settei-cohort.md) | None | None | In Progress |
| 141 | Expose Shikigami inspection to Keiro UI with the ops blueprint | [141-expose-shikigami-inspection-to-keiro-ui-with-the-ops-blueprint.md](../plans/141-expose-shikigami-inspection-to-keiro-ui-with-the-ops-blueprint.md) | 140 runtime stage | None | Complete |

## Dependency Graph

Complete the runtime stage of 140, then start 141. The deferred Baikai and Settei configuration stage does not affect the UI interface. The ops blueprint checks the resolved server for Keiro 0.26 or newer. Its acceptance also needs a working configuration loader, migrated database, matched scaffold tool and functioning inspection host. Child 140 hands over that runnable baseline with the pre-upgrade aggregate display evidence. Child 141 owns the end-to-end gateway check.

## Integration Points

**Dependency graph and packaging.** Child 140 owns the target versions, Cabal and Mori bounds and frozen runtime closure. Child 141 consumes those versions, extends the scaffold recipe in `Justfile`, includes the emitted modules in the consuming Cabal component and installs the topology with the role assets. It revalidates the role packages after adding the asset.

**Running system.** Child 140 owns migration ordering, checked Settei dispatch and adapting existing ops hooks to the new signatures. Child 141 owns the topology and inspector values supplied to those hooks. Both use the real server and worker lifetimes described in [the inspection runbook](../operations/inspection.md). Child 141 first follows one real aggregate from its map node to an existing display through the packaged server, before expanding to all applicable surfaces.

**Browser access.** Child 141 owns the Shikigami target entry, prefix mapping and deployed-browser evidence, or the exact configuration handoff if another repository owns deployment. The blueprint asks for raw stream browsing. ADR 0071 restricts that permission. Exercise permitted capabilities and test restricted reads explicitly. Any decision to expand the grant needs a revised ADR and an authorized design before implementation. Keep the external deployment result visible until exercised.

## Progress

Child 140 completed its runtime stage with Keiro 0.26, Kioku 0.14 and the supporting cohort. The frozen macOS roles passed a populated upgrade from base `3adef3b582b1e28868633c88e038396ed5233398`, including timer execution and aggregate inspection. Child 141 qualified the packaged topology, application displays and per-worker connections in the real console through a local gateway. The Settei stage still requires a compatible published Baikai Agent bound. Managed deployment verification remains pending with the configuration owner, `mori://tan/tan-app-infrastructure/packages/tan-keiro-ui`.

## Surprises & Discoveries

The published Kioku core currently pinned by Shikigami requires Keiro 0.22. The compatible Kioku 0.14 release entails the same four Keiro migration edges plus adapter work. Child 140 can use Seihou's edge receipts to apply shared work once. [Kioku upgrade blueprint](mori://shinzui/kioku/blueprints/kioku-upgrade).

Baikai Agent links into the installed launch command and shares its Settei environment values with Shikigami. Both the pinned 0.2.0.4 and the latest 0.3.0.0 release cap the Settei packages below 0.3. The isolated solver rejects the latest release as well. [FRIC-129](../friction-log/129-published-baikai-agent-limits-shikigami-to-settei-0-2.md) · [Baikai Agent](mori://shinzui/baikai/packages/baikai-agent).

## Decision Log

2026-11-28 — Qualify pg-migrate through Shikigami's populated-database upgrade and repeat apply. A separate pg-migrate version-bump plan would have no published target beyond the version already deployed in the build graph.

2026-11-28 — Extend the existing administrative host. The separate listener and the worker-local processor providers already implement Shikigami's authority and lifetime rules. The new integration owns topology, discovery and gateway routing.

2026-11-28 — Qualify the Keiro/Kioku runtime and the composed pg-migrate path first. Defer Baikai Agent and Settei 0.3 to a second stage when their published bounds agree.

2026-11-28 — Start child 141 against child 140's accepted runtime stage. Its topology and gateway contracts use the qualified Keiro APIs and the existing checked inspection settings.

## Outcomes & Retrospective
