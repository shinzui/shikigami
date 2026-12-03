# 0141. Machine absence is a queued state, and a transfer across a partition starts over at an explicit base

Date: 2026-12-03

Status: accepted


## Context

[MasterPlan 21](../masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md)
runs a worker's workspace on an enrolled machine. The machine's daemon connects outbound
to the gateway
([ADR 0137](0137-machines-prove-an-ed25519-key-per-session-over-a-pinned-gateway-certificate.md)),
keeps no central credential and retains its receipts until they are acknowledged
([ADR 0138](0138-the-machine-daemon-is-a-thin-executor-that-holds-no-central-credential.md)).
It admits a command only within its binding and its approvals file
([ADR 0139](0139-a-machine-admits-a-command-only-within-the-intersection-of-its-binding-and-its-approvals-file.md)).
Plan
[122](../plans/122-place-assignments-on-machines-and-relay-durable-commands-with-absence-and-partition-fencing.md)
relays the central runtime's commands to the machine and moves a worker session off it.

A laptop sleeps, loses its network or is switched off, and the central runtime cannot
tell these apart from a slow command. [ADR 0063](0063-handoffs-establish-epochs-only-after-fences-and-versioned-owner-receipts.md)
lets a successor own a workspace only after the former writer is fenced and its effects
settled. Neither is possible while the machine is unreachable, and a session's transfer
must still be able to finish.


## Decision

- **Absence is a durable queued state, and a timeout is never a failure.** A command is
  a row in `machine_commands`, `CommandQueued` until a session delivers it and
  `CommandDelivered` until its receipt settles it. Nothing moves on time alone. A tool
  call that times out throws, so the executor keeps its uncertain-effect reservation
  ([ADR 0060](0060-safe-recovery-spends-new-attempts-and-retains-independent-receipts.md));
  the receipt is published to the attempt whenever it arrives.
- **Delivery is at least once, and execution at most once per command ID.** Every new
  session is sent each unsettled command again. The daemon's ledger answers a known
  command ID from its record and never runs it twice. Enqueue converges on a digest of
  the request, so a retried tool call reuses its command.
- **A pending fence precedes every other exchange.** A fence recorded for a machine is
  sent in `Welcome`, and in a `Fence` frame when it is recorded during a session. The
  gateway delivers no command to a new session until the machine has applied every fence
  `Welcome` sent. The daemon then refuses every command below the fenced epoch.
- **A connected machine is fenced in place.** The transfer's fence is a `FenceOwner`
  command. Once the machine has settled the workspace and its earlier receipts have
  settled every effect, the successor resumes the same workspace (ADR 0063, unchanged).
- **A transfer away from an absent machine waits for an operator's explicit base.**
  Until `machines relocate --transfer --base --operator` records a full commit ID, the
  transfer stays unresolved and changes nothing. The base must be one of the
  repository's approved revisions, and the successor's host refuses it unless it is the
  successor grant's approved base. The same base again converges; another is refused.
- **Then the transfer starts the successor over and leaves the former workspace
  frozen.** In one transaction the route freezes the workspace under its former owner,
  records the pending fence, and supersedes the former owner's queued and delivered
  commands. It answers `SupersededAcrossPartition` with a `PartitionProof`. The
  successor is established through `HandoffProof`'s `RelocatedHandoff` and the
  `TransferRelocated` stage. Its first assignment allocates a new workspace at the base
  on its own grant's site, and its later assignments resume it. The former workspace is
  never merged back, and a late receipt from it settles only the former attempt's
  accounting.
- **Once relocated, a transfer stays relocated.** A transfer with a recorded pending
  fence answers the same partition proof after the machine returns. The ownership
  provider asks again and must get the same proof.


## Alternatives rejected

- **Failing a command, or the machine, after a timeout.** A command that timed out may
  still run. Failing it would let a retry or a successor act beside it.
- **Copying the former workspace to the successor.** Its files may include effects no
  receipt has reported, and the request forbids moving a workspace by copying it.
- **Choosing the base automatically, such as the last committed head.** The central
  runtime does not know which of the absent machine's effects happened, so the choice of
  what the successor starts from is the operator's.
- **Expiring the transfer's wait instead of asking for a base.** It would make a
  partition indistinguishable from slowness again.


## Consequences

- A session on an absent machine keeps its owner until an operator acts. The operations
  guide (`docs/operations/machines.md`) describes `machines relocate`.
- Work done on the absent machine after the partition is lost to the session. It stays
  in the frozen workspace on that machine for an operator to inspect.
- `HandoffProof` encodes a settled handoff exactly as a bare `FenceProof`, so stored
  objective commands and ownership receipts written before it keep matching.
