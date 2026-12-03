---
type: "Capability"
title: "Enrolled machine daemons"
description: "Run governed workspace work on enrolled machines through outbound daemons that hold no central credential, with durable relay, partition fencing and operator inspection."
capabilityId: "CAP-39"
provider: "mori://shinzui/shikigami"
status: "shipped"
stability: "experimental"
since: "unreleased"
packages: ["machine-pack", "machine-distribution", "kikan-shikigami", "shikigami-migrations"]
interface: ["MachinePack.Protocol", "MachinePack.Store", "MachinePack.Policy", "shikigami-machine-admin machines", "shikigami-machine"]
tags: ["workspace", "machines", "operations"]
generated:
  by: "process:claude-code"
  at: "2026-12-03T14:30:00Z"
requires: ["CAP-30", "CAP-33", "CAP-37"]
evidence:
  - kind: test
    resource: "packs/machine-pack/test/MachinePack/RelaySpec.hs"
    proves: "Relay, absence, connected fences, partition relocation and revocation against an in-process daemon on PostgreSQL."
  - kind: test
    resource: "packs/machine-pack/test/MachinePack/AdmissionSpec.hs"
    proves: "A machine admits a command only within its binding and its approvals file."
  - kind: test
    resource: "packs/machine-pack/test/MachinePack/CommandStoreSpec.hs"
    proves: "Command convergence, settlement, supersession, inspection and gauges."
  - kind: guide
    resource: "docs/operations/machines.md"
    proves: "Enrollment, the daemon, revocation, relocation, inspection, metrics and exit statuses."
---

# Enrolled machine daemons

## Provides

A worker's or local operator's workspace can live on an enrolled machine instead of the central host. The machine's daemon connects outbound to a gateway over pinned TLS, proves an Ed25519 key per session, admits each command only within the central binding and its own approvals file, and retains every receipt until the central side acknowledges it. Absence is a queued state, never a failure. A transfer away from a connected machine fences it in place; a transfer away from an absent machine starts the successor in a new workspace at an operator's explicit base and leaves a fence the machine applies first when it returns. Operators inspect machines and their outstanding work centrally, and each daemon locally.

## Adopt

Follow [Enroll and run machines](../operations/machines.md): make the gateway certificate, start `shikigami-machine-gateway`, offer and approve a machine with `shikigami-machine-admin machines`, enroll and run `shikigami-machine` with its approvals file's `machine` section, and grant an agent the `machines:<name>` workspace site. The configuration keys are in [Configuring Shikigami](../operations/configuration.md#machines-pack-settings).

Requires [CAP-30](repository-catalog-admission.md), [CAP-33](local-operator-runs.md) and [CAP-37](flow-pack-composition.md).

## Evidence

- [RelaySpec.hs](../../packs/machine-pack/test/MachinePack/RelaySpec.hs) covers relay, absence, connected fences, partition relocation and revocation against an in-process daemon on PostgreSQL.
- [AdmissionSpec.hs](../../packs/machine-pack/test/MachinePack/AdmissionSpec.hs) covers admission within the binding and the approvals file.
- [CommandStoreSpec.hs](../../packs/machine-pack/test/MachinePack/CommandStoreSpec.hs) covers command convergence, settlement, supersession, inspection and gauges.
- [machines.md](../../docs/operations/machines.md) covers the operator's procedures.

## Limits

A machine without a qualified containment profile, including every Mac, hosts provisioning, edits and Git but refuses process tools. Integration runs only when every workspace involved shares one machine. The qualification across severable machines is plan 123's matrix, not yet run; until then the relay's absence and partition cases are proved against an in-process daemon.
