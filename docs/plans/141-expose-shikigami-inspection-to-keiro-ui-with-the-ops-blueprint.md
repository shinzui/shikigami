---
id: 141
slug: expose-shikigami-inspection-to-keiro-ui-with-the-ops-blueprint
title: "Expose Shikigami inspection to Keiro UI with the ops blueprint"
kind: exec-plan
created_at: 2026-11-28T20:16:18Z
intention: "intention_01m8hwr35aemgrffz6c2r14k3f"
master_plan: "docs/masterplans/23-upgrade-keiro-pg-migrate-and-settei-and-expose-shikigami-operations-to-keiro-ui.md"
provenance:
  created_by:
    model: "gpt-6.2-astra"
    harness: "codex-cli"
    at: 2026-11-28T20:16:18Z
---

# Expose Shikigami inspection to Keiro UI with the ops blueprint

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).

## Purpose / Big Picture

An operator selects Shikigami in Keiro UI, sees the topology generated from the service's checked workflow declarations, and follows an aggregate to a live, redacted instance. The console also shows queue metadata and the actual worker's processor state. Verify these behaviors through the same authenticated HTTP and WebSocket paths that the browser uses.

## Progress

- [ ] The ops blueprint has run on the qualified service. Its normal scaffold and verification commands produce, package and check one canonical topology.
- [ ] The running, packaged inspection host serves that topology and resolves application aggregate instances with the existing display permissions.
- [ ] A browser-visible target works through the gateway for the supported HTTP and WebSocket surfaces, with per-worker selection and an operator runbook. Record externally owned deployment verification separately when it is pending.

## Surprises & Discoveries

Shikigami already composes four inspection protocols. Its Kiroku provider explicitly disables raw stream browsing, and its six aggregate displays select allowed registers. Installing generated defaults wholesale could disclose more than the current grant.

## Decision Log

2026-11-28 — Use the existing administrative mount and its application-owned inspectors. Preserve equivalent lookup, stream selection, folded state and redaction while making topology categories discoverable.

## Outcomes & Retrospective

## Context and Orientation

Hard prerequisite: [the released cohort](140-qualify-the-released-keiro-pg-migrate-and-settei-cohort.md) is Complete, including a packaged server, a migrated fixture and a pre-upgrade aggregate read. Work from the consumer repository root. The producer's `keiro-ui-ops` is a standalone Seihou **agent blueprint**, installed from the Keiro repository. It requires resolved Keiro 0.26 or later. Its output belongs in Shikigami. [Ops blueprint](mori://shinzui/keiro/blueprints/keiro-ui-ops) · [Generated inspection catalog](mori://shinzui/keiro/okf/user-documentation/concepts/DOC-32) · [Topology](mori://shinzui/keiro/okf/user-documentation/concepts/DOC-35) · [Console deployment](mori://shinzui/keiro-ui/okf/user-documentation/concepts/DOC-3).

The authoritative specification is `domain/shikigami.keiro-workspace`. The `Justfile` scaffold writes modules under `shikigami-core/src`. The shared hooks in `shikigami-core/inspection/Shikigami/Inspection/Catalog.hs` are consumed by both the embedded operator CLI and the HTTP runtime. They carry aggregate displays, a replay audit and a projection catalog. `shikigami-core/src/Shikigami/Inspection/Aggregates.hs` currently registers ExecutionLifecycle, WorkerSessionLifecycle, MandateLifecycle, ObjectiveLifecycle, ObjectiveTurnAdmission and RunEvidence with explicit field allowlists. The DSL and the runtime catalogs must agree about what each selector means.

`shikigami-core/inspection/Shikigami/Inspection/Runtime.hs` owns the HTTP router, bearer authentication, `metadataRead` path allowlist, dedicated connection pool, bounded reads, feeds and cleanup. `shikigami-server/src/Shikigami/Inspection/Server.hs` hosts durable inspection. `shikigami-workers/src/Shikigami/Inspection/Consumer.hs` brackets each consumer's actual Shibuya master. The `SHIKIGAMI_INSPECTION` Settei binding enables this separate listener per role. The server mounts `/keiro`, `/kiroku`, and `/pgmq`. Running consumer processes additionally mount `/shibuya`. The ordinary application HTTP server and agent credentials belong to a different boundary. [Runbook and route policy](../operations/inspection.md) · [Administrative inspection](../adr/0071-first-release-inspection-is-an-isolated-administrative-runtime.md) · [Public API authentication](../adr/0047-public-api-authentication-is-a-verifier-at-the-vertical-mount.md).

Keiro owns the versioned topology JSON, its canonical bytes and their digest. The application owns its installed asset path, service selection and display authority. The packaged binary must find the same artifact when launched outside the checkout. [Keiro topology decision](mori://shinzui/keiro/okf/adrs/concepts/ADR-62) · [Role packaging](../adr/0039-deployment-roles-share-a-frozen-cabal-source-closure.md) · [v1 surface rules](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md).

## Plan of Work

**1. Run the blueprint and generate a checked asset.** Resolve the production server, confirm the actual dependency version, then run the blueprint below from this checkout. Give it the local inspection policy, the existing host and the ownership boundary. Reconcile its changes in the working tree. Add `--topology-out domain/shikigami.topology.json` to the current scaffold, retaining its workspace, output layout and create-once files. Include the emitted inspection modules from the Cabal fragment. Add the generator's freshness check to the normal gate *before* any invocation that overwrites the file. Package the same bytes with the role through `nix/qualification-package.nix`, `flake.module.nix` and the consuming Cabal package as needed. Test installed lookup from a different working directory and fail clearly if an enabled host cannot load its artifact. Disabled inspection must still start without allocating a listener.

**2. Mount the topology and live catalogs.** Load the canonical document once during enabled-host startup and supply it via the released `Keiro.Ops.AppHooks.serviceTopology` field. Extend the existing `metadataRead` policy for the two topology GETs. Keep CLI hooks, replay audit, projection catalog, transport limits and cleanup intact. Compose the generated workspace catalogs using their descriptor lists, substituting application overrides by the intended category. Validate uniqueness at startup. Compare generated selectors to the six existing display names. Retain meaningful legacy aliases and the original stored stream mapping. Validate newly generated displays against the existing field policy. Inventory persisted process managers against registered worker code. For a real manager, mount and validate its descriptor and make its DSL node match the actual writer. Record an empty process catalog when the runtime has none. Durable workflows and Shibuya processors have their own representations.

Start with one seeded aggregate through the delivered host. `RunEvidence` is a good override witness because its current display only contains the run evidence ID and run ID. Use the pre-upgrade fixture to compare list membership, returned ID, physical stream, version, folded state and displayed keys. Then check the entire catalog against the topology, including saga categories if present, and a representative instance from a generated writer. Extend the existing Haskell HTTP, socket, display and consumer suites where they lack this coverage.

**3. Connect the browser.** Discover the actual console catalog and gateway owner. Use one version-1 target for the service/environment, routing the composed prefix to the existing host and per-worker Shibuya bases to their owning processes. For example, map browser `/inspection/dev/shikigami/keiro/topology/show` to server `/keiro/topology/show`. Proxy the other authorized surfaces similarly. Preserve query strings, encoded IDs, Origin and HTTP upgrade. Serve the exact console configuration and API routes ahead of any single-page app fallback. The gateway authenticates the user and supplies the appropriate upstream read bearer for HTTP and WebSocket handshakes. Keep bearer secrets on the server side. Verify queue metadata, processor rows and Kiroku metrics within Shikigami's display grant. Kiroku raw events and PGMQ message bodies remain restricted even where the generic blueprint asks to browse them.

Update [the inspection runbook](../operations/inspection.md) with the actual host startup, target JSON, each HTTP/WebSocket mapping, credential source, browser checks and worker identifiers. If an external repository owns the live gateway, produce its concrete entry and mapping with the canonical project reference there in the handoff. Exercise a local gateway with the real console and packaged host in the meantime. Record the actual deployed-browser result when available. A handoff establishes support in this repository but leaves external deployment proof pending.

## Concrete Steps

From the repository root, use the project development shell. Resolve the server executable and verify the version before applying the blueprint. The first install uses the producer's registry. If the installed registry lacks the blueprint, use the checked, registered producer checkout as described below.

```bash
cabal build --dry-run exe:shikigami-server
jq -e '[."install-plan"[] | select(."pkg-name" == "keiro") | ."pkg-version"] | unique | length > 0 and all(.[]; (split(".") | map(tonumber)) >= [0,26])' dist-newstyle/cache/plan.json
seihou install https://github.com/shinzui/keiro.git --module keiro-ui-ops
seihou agent run keiro-ui-ops 'Extend the existing Shikigami administrative host. Follow docs/adr/0071-first-release-inspection-is-an-isolated-administrative-runtime.md and docs/operations/inspection.md for display authority and worker ownership.'
```

If installation by name is unavailable, use the same prompt with `seihou agent run "$keiro_checkout/blueprints/keiro-ui-ops"`, where `keiro_checkout` is the path returned by `mori registry show shinzui/keiro --full`. Verify its descriptor and producer revision. Use one execution path and record the result.

After wiring the normal scaffold and startup paths, stage intentional generated changes, set `UPGRADE_BASE` to the saved pre-upgrade commit and run:

```bash
cabal run -v0 keiro-dsl -- topology domain/shikigami.keiro-workspace --check domain/shikigami.topology.json
just keiro-gate "$UPGRADE_BASE"
cabal test shikigami-server-test shikigami-workers-test -j1 --test-show-details=direct
just api-baseline
nix build --no-link .#shikigami-server .#shikigami-worker
```

Use an enabled loopback inspection profile, a disposable migrated database and a secret read credential as described in the runbook. With `OPS_BASE` set to the composed Keiro base URL and the read token available only in the operator shell, verify exact bytes and digest:

```bash
probe_dir=$(mktemp -d)
curl -fsS -H "Authorization: Bearer ${INSPECTION_READ_TOKEN}" "$OPS_BASE/topology/show" -o "$probe_dir/show.json"
cmp domain/shikigami.topology.json "$probe_dir/show.json"
digest=$(shasum -a 256 domain/shikigami.topology.json | cut -d' ' -f1)
curl -fsS -H "Authorization: Bearer ${INSPECTION_READ_TOKEN}" "$OPS_BASE/topology/summary" |
  jq -e --arg hash "sha256:$digest" '.document_sha256 == $hash'
```

## Validation and Acceptance

Build the normal package. Scaffold twice and compare the generated tree and topology byte-for-byte. Change a disposable copy of the topology and verify `topology --check` fails before any regeneration can repair it. Launch the installed service away from the checkout. Check topology service name, schema ID and digest, and verify the authenticated read through both the native prefix and the browser gateway. Missing or wrong credentials must receive 401. Protected payloads and read-token mutations must still be refused. A JSON shape or exact-byte check is required for success through a gateway that also serves HTML.

Compare every aggregate node's `details.category` to the names returned by `GET /aggregate/types`. Account for any documented aliases. Follow the selector into `/aggregate/list?name=…&limit=10`, then URL-encode a returned `aggregate_id` and request `/aggregate/show?name=…&id=…`. Compare the override result with the retained fixture and assert that protected fields are absent. For applicable process managers verify a real persisted correlation from the list through show. Prove the console renders the map and drill-down, permitted Kiroku metrics and queue rows, and effective capability restrictions. Switch to each deployed worker and match its visible processor rows to its own master. Verify the real Origin and HTTP upgrade through the gateway on `/keiro/ws`, `/kiroku/ws/metrics`, `/pgmq/ws` and each worker's `/shibuya/ws`. Retain the target URL, process/port bindings, status and redacted fixture observations. An unavailable live deployment remains an open integration gate in the parent.

## Idempotence and Recovery

The blueprint can inspect an existing adoption on rerun. Review partial diffs and receipts before retrying. Rebuild topology and catalogs from the same workspace, keeping create-once source and reviewed overrides. A stale or corrupt installed asset should refuse enabled inspection startup. Revert a bad routing change by restoring the prior catalog entry and upstream mapping. Run all behavioral checks on disposable resources and keep database and gateway credentials out of evidence.

## Interfaces and Dependencies

The endpoint contract belongs to [Keiro ops HTTP](mori://shinzui/keiro/packages/keiro-ops-http). The generated catalog and `AppHooks` use the packages qualified by [the dependency upgrade](140-qualify-the-released-keiro-pg-migrate-and-settei-cohort.md). This child owns the delivered topology file, freshness gate, installed lookup, route authorization, catalog and browser contract. Preserve per-role lifetime, per-surface permissions and the single frozen dependency graph.
