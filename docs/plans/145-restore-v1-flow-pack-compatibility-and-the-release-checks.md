---
id: 145
slug: restore-v1-flow-pack-compatibility-and-the-release-checks
title: "Restore v1 flow pack compatibility and the release checks"
kind: exec-plan
created_at: 2026-12-14T17:49:14Z
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-14T17:49:14Z
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-14T17:51:00Z
      mode: "implement"
      note: "Restore the conventions gate and verify v1 pack construction"
---

# Restore v1 flow pack compatibility and the release checks

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture


A pack author can build the v1 example against today's flow SDK. A maintainer can check that contract and run the conventions gate before preparing an operator deployment. This is the first slice of [the deployment audit](../evidence/deployment-readiness-2026-12-14.md).


## Progress


- [x] 2026-12-14. The Haskell gate and all 13 checker tests passed. The repository checker rejected a lazy field in an isolated checkout and accepted the strict version.
- [x] 2026-12-14. The v1 example compiled, all 21 surfaces passed and the machine and Kikan binding suites retained their service registrations.


## Surprises & Discoveries


The name comparison treated required fields as additions. GHC reported GHC-95909 for both workspaceSites and directorySources on the v1 pack.


## Decision Log


On 2026-12-14, use an actual consumer as a regression check. Pinning an export list alone cannot establish source compatibility.

On 2026-12-14, restore the tagged v1 record and offer a second constructor for service packs. [ADR 143](../adr/0143-keep-the-v1-flow-pack-constructor-stable.md) records the migration for the two intervening shapes and the loss of the intermediate workspaceSites construction label. The [guide](../user/flows.md#the-pack-value) covers both. Review and pin the directory help on both admin commands including the check verb.


## Outcomes & Retrospective


The API checker now builds a frozen consumer in tools/api-baseline/src/ApiBaseline/Check/FlowPackV1.hs and checks its default registrations. The original example from api-baseline-v1 compiled unchanged. The two later literals in the audit now require the documented migration. Use the common record fields or both constructors when consuming arbitrary packs.

Passed on arm64 macOS with 881 core, 150 machine, 91 binding, 45 distribution, 97 server and 45 baseline-tool tests. Targeted checks covered nine repository evidence, four durable remote MCP and 23 worker file-provider cases. The 11 kernel checks passed, as did the full API gate including Keiro. No live service was deployed. The next deployment task is packaging the Kikan service in [plan 31](31-deployable-service-stack-process-compose-packaging-and-configuration.md).


## Context and Orientation


A pack is a Haskell value that supplies flows or services to a distribution. [ADR 129](../adr/0129-the-kernel-owns-primitives-and-use-cases-ship-as-declarations-or-packs.md) confines pack dependencies to the SDK. [ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md) promises compatibility at the v1 tag. [ADR 135](../adr/0135-machine-daemons-ship-as-a-pack-behind-a-kernel-workspace-site-port.md) and [ADR 142](../adr/0142-a-directory-snapshot-admits-work-only-within-its-freshness-bound-and-a-live-source-is-a-binding.md) added optional services as mandatory record fields. [ADR 2](../adr/0002-generated-code-is-not-formatted.md) leaves generated files to Keiro. Review against [workflow versioning](../workflow-versioning.md). No workflow steps or stored values change.


## Plan of Work


First fix the versioned banner recognition in tools/style/check_haskell.py. Extend tools/style/test_check_haskell.py with positive and negative examples. Correct the hand-written findings from the checker and register the directory CLI in tools/style/module-ownership.json alongside the other server commands.

Then restore the original constructor in shikigami-core/src/Shikigami/Flow/Pack.hs. Keep machine and Meibo registrations available to the distribution and move ordinary pack values back to the original form. Make the Justfile api-baseline recipe exercise a v1 consumer. Review changes before updating only the affected pins.


## Concrete Steps


From the checkout root inside the development shell, run the following. Compare the old example before and after using the audit reproduction.

```bash
just haskell-conventions
just kernel-fitness
cabal build api-baseline shikigami shikigami-local shikigami-agent-run shikigami-machine-admin shikigami-machine shikigami-core kikan-shikigami-binding flow-pack-examples
cabal test machine-pack-test kikan-shikigami-binding-test -j1 --test-options='--num-threads=1'
just api-baseline
```


## Validation and Acceptance


Expect a clean repository check and a failing lazy field control. Require the v1 example to build with no new fields and the machine and Kikan bindings to expose their registrations. Require all 21 public checks to pass, including Keiro against api-baseline-v1.


## Idempotence and Recovery


Checks are repeatable in the project shell. Inspect a failure before re-pinning. Restore the reviewed snapshots from version control if an unrelated surface moved. No migration or deployment is involved.


## Interfaces and Dependencies


Shikigami.Flow.Sdk exports FlowPack to consumers. Use the existing Cabal project, GHC 9.12.4 and the Keiro 0.26 generator. No dependency changes are needed.
