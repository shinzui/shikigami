# 0149. Operator reads follow owner evidence and visibility

Date: 2026-12-26

Status: Accepted 2026-12-27 under [MasterPlan 26](../masterplans/26-explain-agent-progress-and-model-usage-to-operators.md).

## Context

An approval can be answered while the parent remains suspended and an inbox file survives.
A model receipt can settle after the run ends. Both reads cross ownership boundaries. A child
may be attributable to a parent without being visible to everyone who can read that parent.

## Decision

Keep the lifecycle under [ADR 49](0049-public-run-status-composes-owner-reads-and-admission-receipts.md).
Compose additional facts through owner reads. A local action needs current evidence along the
whole dependency path, including the pending decision and a matching local ask. An incomplete
or changing path supplies no action. The public review id can lead to inspection. Only the
approval owner may use the private token to resolve it.

A running child link alone cannot identify the current generation. Require the current
spawn record, absence of the child result and matching workflow identities. Respect any
recorded awaited step. For a parked execution also require the active operation and its
unresolved permission. Recheck the path after local IO and use the earlier permission or
decision deadline. Unknown siblings and missing history cannot justify an action.

A metadata-only caller supplies no local inbox reader. The explanation still reports confirmed
dependencies and their generations, with no filesystem lookup or local action. A background
operation becomes a wait only when its owner confirms that foreground progress depends on it.

Report usage from actual attempts. Reuse the owning receipt transaction for observations
and preserve each known measurement across replay and reconciliation. Missing measurements
remain unknown. Reporting never authorizes transport or changes the settlement rules in
[ADR 52](0052-assignments-pin-whole-run-selection-and-account-every-provider-attempt.md).
Discarding a result leaves its attempt in the totals. Reusing the result adds no dispatch.
A complete inventory with no calls establishes a zero attempt count. Its token and cost
measurements remain absent. Historical gaps cannot establish even the attempt count.

Record the admitted run or turn before dispatch. Keep the precise assignment, workflow
generation, message and session where applicable. Never reconstruct historical turn
ownership from the current session. A decision can have its own selected assignment.
Use the mapped selection receipt once, or the separate root receipt or unassigned call
identity. A late receipt can extend the observations only through accepted settlement.
Rate estimates stay separate from provider reports, with per-call rounding and explicit
coverage. Reasoning tokens form a subset of output.

Local reads use the local operator's authority. For HTTP, [ADR 47](0047-public-api-authentication-is-a-verifier-at-the-vertical-mount.md)
supplies identity. Require a configured run-read grant for the verified caller and agent,
and a matching original request owner for that run. Exclude anonymous admissions. Apply the
same check to each separately owned run before including its attempts. All subtotals,
coverage, groups and completeness claims describe the visible scope alone. Read the
request ownership, membership and receipt pages under one repeatable-read snapshot.
Aggregate the whole authorized scope even when the local operator requests a later page.

## Alternatives rejected

A parent association or scheduled wake can outlive the wait. Neither establishes that an
operator can act. A session or shared budget can span multiple assignments. Summing its
balance misattributes work, and filtering names after aggregation still discloses hidden spend.

## Consequences

The same terminal run can acquire more complete usage without changing lifecycle. Local
and served totals agree for equal scopes. A caller lacking positive authority receives
the existing run response without usage. No public approval endpoint or issuer integration
is required. [Plan 159](../plans/159-explain-which-dependency-is-holding-an-agent-run.md)
and [Plan 160](../plans/160-report-model-usage-and-cost-by-run-and-conversation.md) own the
implementation proofs.
