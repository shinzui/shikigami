# 0138. The machine daemon is a thin executor that holds no central credential

Date: 2026-12-01

Status: accepted


## Context

[MasterPlan 21](../masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md)
runs governed work on enrolled machines: a laptop or a second server whose daemon
connects outbound to a central gateway
([ADR 0137](0137-machines-prove-an-ed25519-key-per-session-over-a-pinned-gateway-certificate.md)).
The workspace supervisor that hosts work on the central host today opens the central
database, verifies migrations and keeps its reservations, epochs and receipts in
PostgreSQL. Running that process on a machine would give every machine a central
database credential. A compromised machine could then reach every other machine's
work, which IR-20 forbids.

The MasterPlan's decision of 2026-11-04 placed the daemon binary in
`shikigami-workers`. [ADR 0135](0135-machine-daemons-ship-as-a-pack-behind-a-kernel-workspace-site-port.md)
moved the machine concept into `packs/machine-pack`. Plan
[119](../plans/119-enroll-machines-and-hold-outbound-daemon-sessions-with-revocable-identities.md),
Milestone 3, lands the daemon role, so this record states what that role may hold.


## Decision

- **The daemon keeps only machine-local state.** That is its Ed25519 key and identity
  (`MachinePack.Identity`), its local policy
  ([ADR 0136](0136-a-machine-local-policy-is-the-local-operator-approvals-file.md)),
  the fences it has applied and the receipts the gateway has not acknowledged. All of
  it lives in fsynced files under a state directory that only its user can reach.
- **Every reservation, epoch, receipt row and attempt stays central.** They remain in
  the central PostgreSQL stores. Receipts reach them through the gateway and the
  existing independent late-receipt path. The daemon is never a second owner of any
  of them.
- **The daemon role refuses central credentials before it starts.**
  - `MachineDaemonRole` forbids `database.connection_string`, every key under
    `kafka.` and every key under `credentials.providers.`. The test is a prefix test,
    so a key added later under those prefixes is forbidden without an edit.
  - A forbidden key supplied by a configuration file, the environment or the command
    line ends resolution with exit status 4. The message names the key, and the
    variable when the environment supplied it. A default never counts as supplied.
  - The check runs before diagnostics, so `--check-config` reports the same refusal.
  - The check reads the supplied sources, not the resolution report. A key in an
    unselected configuration branch has no node in the report but is still refused.
- **The daemon's code links no worker or server package.** The `machine-pack:daemon`
  sublibrary and the `shikigami-machine` executable depend on `shikigami-core` and
  the machine pack only, not on `shikigami-workers` or `shikigami-server`.
- **This supersedes the 2026-11-04 decision** to put the daemon in
  `shikigami-workers`, together with ADR 0135.


## Alternatives rejected

- **A daemon that opens the central database.** It would hand every machine the
  credential that reaches every other machine's work.
- **A machine-local database for reservations and receipts.** It would duplicate the
  central bookkeeping and create a second owner of epochs. Fsynced files already
  prove atomic receipt publication in the file provider.
- **Documenting the forbidden keys without enforcing them.** Development shells
  export `PG_CONNECTION_STRING`, so a daemon started from one would quietly inherit
  a central credential.


## Consequences

- An operator runs the daemon with an explicit, minimal environment. The operations
  guide, [docs/operations/machines.md](../operations/machines.md), gives a shell
  function for it and says to list only the daemon's own variables in a `launchd` or
  `systemd --user` unit.
- Every later machine feature (policy, ledger, host operations, relay) works through
  the session and the receipt path. None of them may add a central store or a
  provider credential to the daemon.
- `roleForbiddenEnvironment MachineDaemonRole` lists the eleven environment
  variables. The session check runs the daemon without them, and it is the list to
  update when the kernel binds a new variable under a forbidden prefix.


## Amendment, 2026-12-03: the contained backend

[Plan 121](../plans/121-host-workspace-operations-on-the-machine-with-local-deadlines-and-retained-receipts.md)
added the contained backend for Linux machines. Its decisions refine this record.

- **The daemon links one worker sublibrary, `shikigami-workers:physical`.** It holds
  `Shikigami.Workspace.Physical`, the filesystem, Git object and systemd steps of the
  supervised path. A package-architecture test proves the sublibrary cannot reach the
  database. The daemon still links no store, no server and no worker role.
- **One physical path.** The stock supervisor and the contained backend perform those
  steps only through `Physical`, so no supervised step has a second copy on the
  machine.
- **A contained process sees only its image.** It runs under systemd's
  `RootDirectory` in the immutable image named by `machines.daemon.processImage`, as
  a reserved account. Its environment comes from the image
  (`MachinePack.Host.Contained.containedEnvironment`), never from the daemon's own
  environment.
- **The machine keeps the kernel's settlement facts.**
  - A cancellation writes the launch's private `cancel` marker before the unit is
    stopped, so the collector settles it as cancelled.
  - A launch with no collector evidence is unresolved once it is from another boot
    or a minute past its deadline. It is never launched again.
  - A launch record the daemon cannot read stops the daemon and settles nothing.
- **Admission refuses what the machine could not retain.** A command whose binding
  digest is not a SHA-256 digest is malformed, because a process receipt must repeat
  it ([ADR 0139](0139-a-machine-admits-a-command-only-within-the-intersection-of-its-binding-and-its-approvals-file.md),
  check 1).
