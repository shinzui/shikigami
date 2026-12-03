# 0139. A machine admits a command only within the intersection of its binding and its approvals file

Date: 2026-12-01

Status: accepted


## Context

[ADR 0136](0136-a-machine-local-policy-is-the-local-operator-approvals-file.md) made an
enrolled machine's local-operator approvals file its local policy, with an optional
`machine` section for containment and ceilings. It left open how the daemon decides
one command. Plan
[120](../plans/120-enforce-local-machine-policy-over-typed-bound-commands-with-a-retained-ledger.md)
implements that decision as `MachinePack.Admission.admitCommand`, a pure function of
the policy, the machine's admission state, the time and the command envelope. Plan
[122](../plans/122-place-assignments-on-machines-and-relay-durable-commands-with-absence-and-partition-fencing.md)
maps its refusals onto the central workspace port. This record fixes what
both sides rely on.

A command arrives as a `CommandEnvelope`. Its binding names the machine, the
workspace, the repository, the provisioned commit (`base`), the agent principal and
its resolved owner, the owner epoch, and the origin: a tool dispatch with its claim
generation, or site control. The machine keeps a ledger of the fences it has applied,
the commit each workspace was provisioned at, and every command until the central
side acknowledges its receipt
([ADR 0138](0138-the-machine-daemon-is-a-thin-executor-that-holds-no-central-credential.md)).


## Decision

- **Admission runs ten checks in a fixed order, and the first failure names the
  refusal.**
  1. `MalformedCommand`: the envelope is inconsistent. It was issued after its
     deadline; its binding digest is not a SHA-256 digest; a `Provision` carries a base or another operation lacks one; a tool
     dispatch's claim generation is not above the initial revision; or a path is not a
     valid workspace path.
  2. `DeadlinePassed`: the deadline is at or before now.
  3. `WrongMachine`: the binding names another machine.
  4. `StaleEpoch`: the epoch is below the workspace's applied fence.
  5. `UnknownRepository`: the repository is not hosted, a `Provision` selector is
     neither the entry's base nor an exact commit, or the workspace is not provisioned
     here at the binding's base.
  6. `PrincipalNotApproved`: the file has no entry for the principal and repository.
  7. `OutsidePolicy class`: the entry's capabilities do not allow the operation's
     class.
  8. `UnqualifiedContainment`: a process operation on a machine whose containment is
     `NoProcessTools`.
  9. `OutsidePolicy ProcessClass`: a launch names a rule the entry does not have.
  10. `CeilingExceeded`: work beyond the concurrency ceiling, then a launch beyond the
      smaller of its rule's and the machine's seconds, then output bytes.
      A launch may leave either limit out. The central side does not know the rule,
      which only the machine's approvals file holds. An omitted limit is the smaller of
      the rule's and the machine's, and admission records the limits the launch runs
      with (amended 2026-12-03, plan 122).

  The order is fixed so that the refusal a sender sees does not depend on
  implementation detail. It goes from what the envelope says about itself, through
  where and when it may run, to who may run it and how much. A replay or a stale
  sender is told so before anything about the policy is revealed.
- **The principal is enforced by the machine.** The binding's principal is the
  declared agent name the file is written in. An entry for another agent, or for the
  same agent in another repository, does not admit it.
- **Each binding field prevents one substitution.**
  - The machine id prevents a command for one machine from running on another.
  - The epoch and the fence prevent a former owner from acting after a transfer.
  - The workspace and its provisioned base prevent work in a workspace this machine
    never provisioned, or one provisioned at another commit.
  - The origin's claim generation and the command id prevent a replayed origin: the
    ledger answers a known command id from its record instead of running it again.
- **A fence's `fencedBelow` is the successor's epoch.** An epoch below it is refused,
  and an epoch equal to it is the successor's and is admitted. The fence the ledger
  keeps per workspace is the maximum applied, with the transfer that set it. A
  `FenceOwner` retried for that same transfer is admitted below the fence and marked
  `retriedFence`; the host answers it from the ledger with the retained outcome.
- **A workspace is provisioned from the entry's base or an exact commit.** A selector
  equal to the entry's `base` text is provisioned from it. A full lowercase
  hexadecimal object id (40 or 64 characters) is a partition successor's explicit
  base. Plan 121's host provisions it only if the commit is in the approved checkout's
  object store and reachable from the entry's base, and otherwise refuses
  `UnknownRepository`. The `Provisioned` receipt records the commit before it is
  written, and every later command must name that commit.
- **The ledger converges every command to one receipt.** A known command with a
  receipt is answered with the same receipt. A known command still in progress is
  ignored as a duplicate. A refusal is a receipt like any other: it is recorded, sent,
  retained until acknowledged, and answered again on a duplicate. Only a full ledger
  sends a refusal without recording it.
- **Two properties hold at 2000 generated cases each.** Soundness: whenever a command
  is admitted, every condition above holds, so no envelope can widen the file.
  Monotonicity: a refused command stays refused after any narrowing of the file or
  the state, such as removing a repository, entry, capability or rule, dropping the
  process profile, lowering a ceiling, raising a fence or the in-flight count, or
  removing a provisioned workspace.
- **A platform without a qualified process profile refuses process operations at
  both admission points.** The machine half is check 8, which refuses
  `UnqualifiedContainment`. The central half is site selection: `MachinePack.Site`
  refuses a run whose grant requests `workspace.exec` on a machine that reported no
  containment profile, before any reservation or command row exists. For such a
  machine it also installs no `workspace.exec` adapter (amended 2026-12-03, plan 122).


## Alternatives rejected

- **Checks in any order, returning every failure.** A sender could not rely on which
  refusal it sees, and a stale sender would learn about the policy.
- **Admission that reads the clock, the ledger or the file itself.** A pure function
  of explicit inputs is what makes the properties above testable, and lets the
  handler hold one lock over the read of the state and the decision.
- **Refusals that are logged but not retained.** A duplicate of a refused command
  would then be decided again, possibly differently after a reload, and the central
  side could see two answers for one command.


## Consequences

- `MachinePack.Admission`'s module header repeats the check order. Changing it, or
  the refusal a check returns, changes this record.
- Plan 122 maps each refusal to the kernel workspace port without re-deciding it.
- The approvals file's `workspace.git` capability also allows integration on a
  machine. ADR 0136's list names Git status, diff and commit; integration is the
  fourth Git operation, and an integration names only workspaces provisioned on the
  same machine.
