# 0136. A machine's local policy is the local-operator approvals file

Date: 2026-12-01

Status: accepted


## Context

[IR-20](../improvement-requests/execute-governed-work-through-machine-daemons.md) makes
an enrolled machine the place where governed work is enforced. The machine's operator
writes a local policy, and the daemon admits a command only when both the central grant
and that policy allow it. Plan 119's first draft of
[MasterPlan 21](../masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md)
gave the policy a JSON file and decoder of its own.

The local-operator tier
([ADR 0124](0124-authority-is-selected-by-trust-tier-and-the-local-operator-grants-a-declaration-once.md))
already ships an operator-authored grant: `schema/LocalOperator.dhall`, loaded by
`Shikigami.Trust.LocalOperator.Approvals`. It lists the repositories the operator
approves, with their source and base, and for each agent and repository the
capabilities (`workspace.read`, `workspace.edit`, `workspace.exec`, `workspace.git`),
the approved command rules and a budget. Both files answer the same question for an
operator: what may run on my machine, for which agent and in which repository. The
approvals file is a stable surface of the v1 baseline
([ADR 0133](0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)).


## Decision

On an enrolled machine, the local policy is the machine's local-operator approvals
file. There is no second operator grant format.

- **The same entries mean the same things on a machine.**
  - The machine hosts a repository only if the file has a `repositories` entry for it.
    The entry's `source` is the machine's own checkout, whose Git object store the
    daemon provisions from.
  - A command's binding names an agent principal. The file must approve that agent for
    that repository, or the daemon refuses with `PrincipalNotApproved`.
  - The capability that agent holds on that repository decides which operation classes
    are allowed:
    - `workspace.read` allows read and list
    - `workspace.edit` allows file replacement
    - `workspace.git` allows Git status, diff and commit
    - `workspace.exec` allows process operations, and only through the rules the
      entry names
  - Provision, ownership and cleanup are allowed whenever any of those four classes is.
- **What only a machine needs is one optional record field, `machine`.**
  - It records the containment the machine has qualified: `NoProcessTools`, or the
    systemd process profile and identity range.
  - It records the resource ceilings: concurrent commands, process seconds, output
    bytes and disk bytes.
  - The field is added to `Approvals.default` and decodes as absent. A file written
    with `Approvals::{…}` completion keeps loading unchanged, and a file with no
    `machine` section cannot be served by a daemon.
- **The effective permission is the intersection.** The central grant and the
  authority it composes decide what the runtime asks for. The machine's file decides
  what the machine allows. Nothing in a command can widen the file.
- **The daemon reads the file through the existing loader.** It computes a
  versioned digest of the decoded value, which is the machine's policy revision. It
  reloads the file only on an explicit `shikigami-machine reload` or a restart, and it
  never edits the file.
- **A machine does not use the interactive one-time confirmation.** Only an approvals
  file entry grants a principal on a machine.


## Alternatives rejected

- **A separate JSON policy.** Two vocabularies for the same grant drift apart, and an
  operator who already wrote an approvals file would write a second one in another
  syntax.
- **A new Dhall file next to the approvals.** It splits a single operator decision,
  this agent may edit this repository, across two files that can disagree.
- **Accepting stored terminal confirmations on a machine.** A confirmation records one
  interactive answer on the host where it was given. The daemon runs unattended, and
  the person who answered may not be the machine's operator.


## Consequences

- `schema/LocalOperator.dhall` gains `machine` through a reviewed re-pin of its
  `DhallSchema` entry. Its corpus gains one file that has a `machine` section and
  keeps every existing file.
- `MachineRefusal` gains `PrincipalNotApproved`, so the allowed-principal rule that
  the first draft declared and never enforced is now an enforced refusal.
- Plan 120 owns the extension, the mapping from capability to operation class, and the
  admission function.
