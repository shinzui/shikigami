# 0135. Machine daemons ship as a pack behind a kernel workspace-site port

Date: 2026-12-01

Status: accepted


## Context

[IR-20](../improvement-requests/execute-governed-work-through-machine-daemons.md) asks
for governed workspace operations to run on a machine its owner enrolls, through a
daemon that connects outbound and enforces a local policy.
[MasterPlan 21](../masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md)
was written before the kernel boundary existed. It put a `Shikigami.Machine` namespace
in `shikigami-core` and the gateway and daemon executables in the stock worker package.

[ADR 0129](0129-the-kernel-owns-primitives-and-use-cases-ship-as-declarations-or-packs.md)
has since closed the list of kernel namespaces. A new namespace needs its own ADR, and
the list is meant to shrink.
[ADR 0131](0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md)
composes the kernel two ways: the stock executables know no service, and a
distribution such as `packs/kikan-shikigami` builds one executable per role from a list
of packs.

Enrollment, revocation, a gateway and a threat model with a compromised central runtime
all concern how an organization deploys Shikigami. A routine agent on one Mac needs none
of them. Two composition roots choose a workspace host today:
`Shikigami.Workspace.ConfiguredHost` in the worker, for the supervised Linux path, and
`Shikigami.Agent.Trust` in `shikigami-agent-run`, for the local-operator tier with
[ADR 0125](0125-host-process-adapters-live-in-a-public-local-host-sublibrary.md)'s
`shikigami-core:local-host` adapters. On 2026-12-01 the pack SDK offered no way to
contribute a workspace host to either.

The supervised file adapter (`shikigami-workers/cbits/workspace-files.c`) is
Linux-only. The `local-host` worktree, edit and Git adapters already run on macOS under
the operator's own user.


## Decision

The machine concept ships as a pack, `packs/machine-pack`. The kernel gains one
port and no namespace.

- **Kernel port.** The existing `Workspace` namespace gets a *workspace site*: the place
  a grant's workspace lives.
  - `WorkspaceSite` is closed: `CentralSite`, the default, or `PackSite` with a
    provider name and a checked target.
  - A grant's `site` is omitted in encoding when it is the default. A binding or
    admission snapshot with no site decodes as `CentralSite`, so the durable wire
    changes additively under
    [ADR 0011](0011-defaulted-agent-fields-preserve-journal-codec-compatibility.md)
    and [ADR 0133](0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md).
  - `FlowPack` gains a `workspaceSites` field of site registrations. Each registration
    names its provider and builds a `WorkspaceHost` and durable adapters for a target.
  - Both composition roots consult the registrations: the worker's configured host and
    the local-operator runner. A site whose provider no composed pack registers is
    refused at selection, before anything is reserved.
  - The word is *site* because `placement` already names `SeparateWorktree | InPlace`
    in the local-operator approvals and in `Shikigami.Workspace.Local.Worktree`.
- **The pack.** `packs/machine-pack` owns the machine vocabulary and wire protocol, the
  registry store, the gateway and daemon code, the operator verbs (contributed through
  `adminVerbs`) and the site registration.
  - It obeys the pack rules that `just kernel-fitness` enforces: no `shikigami-` prefix,
    no executable, a test suite, and a main library that depends on the flow and pack
    SDKs only.
  - The gateway and daemon code needs more than the SDKs. It lives in named sublibraries
    (`machine-pack:gateway` and `machine-pack:daemon`), as the Kikan binding's `intake`
    does, and the main library never imports them.
  - The library-less distribution `packs/machine-distribution` builds the executables:
    `shikigami-machine-gateway`, `shikigami-machine`, and the admin, agent-run and worker
    executables composed with the pack.
  - The Kikan distribution lists the pack too. The stock executables stay machine-free.
  - The tables live in `shikigami-migrations`, because no pack owns SQL.
- **Two physical backends on the machine.**
  - Every platform gets the local-host backend, built from `shikigami-core:local-host`:
    a worktree on a run branch at an approved commit, contained edits, Git status, diff
    and commit, and no process tools.
  - A Linux machine with a qualified systemd profile can also use the contained backend,
    which shares `Shikigami.Workspace.Physical` with the stock supervisor and adds
    process tools.
  - A Darwin machine is useful from the first delivery, but only for edits and Git.
- **The daemon holds no central credential.** It refuses to start when database, queue
  or Kafka settings are present. It holds only its key, its policy, its fence ledger
  and its unacknowledged receipts.
- **The kernel does not know what a machine is.**
  - It knows that a site other than `CentralSite` has no objects on the central host.
  - Repository-evidence reads
    ([ADR 0134](0134-durable-flows-read-repository-evidence-at-an-admitted-commit.md)),
    coding-agent workers
    ([ADR 0126](0126-coding-agents-are-durable-workers-and-batch-qualification-is-tier-scoped.md))
    and declared tools
    ([ADR 0127](0127-declared-tools-carry-their-authority-and-reach-each-host-through-one-decision.md))
    refuse an assignment whose site is not central, until a later decision says
    otherwise.


## Alternatives rejected

- **A `Machine` kernel namespace.** It grows the kernel by a concern only organizational
  deployments have, against ADR 0129's direction. It also leaves both composition roots
  hard-wired to one remote implementation.
- **Machine executables in the stock worker package.** The stock executables would then
  carry a gateway role that a routine operator never runs, and ADR 0131's distributions
  could not leave it out.
- **Only the contained backend on the machine.** The operator's machines are Macs, and
  the contained file adapter is Linux-only. The first real use would have to wait for a
  Linux host to be enrolled.
- **Naming the new type `Placement`.** That collides with `SeparateWorktree | InPlace`,
  a stable baseline surface in `schema/LocalOperator.dhall`.


## Consequences

- `FlowPack.workspaceSites` and `WorkspaceSite` are reviewed additions to the pack SDK
  and the durable wire. `just api-baseline` must be re-pinned, and a binding with the
  default site must keep the exact digest it has today.
- A distribution that composes the pack has to be built to use machines. `packs/machine-distribution`
  supplies the local-operator agent-run executable that the first real use runs.
- The pack's daemon sublibrary depends on `shikigami-core:local-host`. Only the contained
  backend needs the worker package's physical modules, and the first milestone that adds
  that backend records whether it links `shikigami-workers` or a public sublibrary of it.
- Cross-machine artifact transport and process tools on macOS are still excluded.
