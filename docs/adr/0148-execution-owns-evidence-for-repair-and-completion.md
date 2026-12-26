# 0148. Execution owns evidence for repair and completion

Date: 2026-12-26

Status: Proposed. Applies to new admissions under [MasterPlan 25](../masterplans/25-make-agent-outcomes-trustworthy-across-failures-and-restarts.md).
The current classifier in [ADR 49](0049-public-run-status-composes-owner-reads-and-admission-receipts.md)
continues to govern legacy runs.


## Context

A playbook can return a structured stop through a successful workflow step. A Skill can
return valid JSON after a failed validation. The previous execution store permitted repair
only for malformed replies and allowed completion on a valid reply. A check in the driver
alone would leave the two durable transitions enforcing different rules.


## Decision

Record the outcome contract at admission, before work can finish. The agent workflow owns
the structured playbook verdict. An approved exception retains the failed checks, as in
[ADR 147](0147-a-gate-decides-by-declared-checks-and-asks-only-when-one-fails.md).
For a Skill requiring a validated commit, the workspace owners attest the applied commit
and settled checks on immutable inputs. The execution store checks those facts against
the frozen requirement when admitting repair and when committing terminal state. Bind the
verdict to the same execution revision and evidence revision as the decision. A stale
decision cannot publish success or spend another repair.

One protected model input format carries repair purpose, source and bounded feedback.
Context selection owns its encoding. A summary made for a repair resumes that repair
under the original limits. It consumes a model turn and leaves the repair allowance
for the actual repair admission. This extends [ADR 56](0056-context-summaries-are-accepted-accounted-model-operations.md)
and preserves the transaction boundary in [ADR 53](0053-execution-lifecycle-and-protected-replay-share-an-atomic-boundary.md).

The parent obtains a bounded outcome from the child owner even on task failure and journals
it before success-dependent effects. Status readers use that same outcome. Cancellation
and infrastructure failure retain precedence. A new run requiring evidence cannot succeed
without it. An unavailable read or corrupt record remains a service error. Historical
admissions and workspace Skills without a requirement keep their existing response contract.


## Alternatives rejected

Parsing a model reply would let the model attest its own work. Checking the workspace on
each status read would let later edits change a terminal answer. A separate repair loop
would bypass accepted operation identities and resource accounting. Treating every absent
outcome as legacy would turn a lost required record into success.


## Consequences

Readers must understand the admission marker and bounded result before writers emit them.
New validation profiles must isolate the candidate from writes and recover the original
receipt across restarts. Unsupported hosts refuse the requirement. The restart tests must
exercise both store transitions, the child-to-parent handoff and the public read.
An isolated profile mounts a tree rebuilt from Git blobs at the workspace
path and mounts only fresh scratch writable. Its identity includes the original
profile and the validation properties. Existing writable registrations retain
their original identity. The supervisor fingerprints the parent, Git tree,
rule revision and workspace content revision. Registration order under the
workspace control lock separates mutations from publication. Even an edit
followed by a revert invalidates the original receipt. Older registrations
lack that order and cannot satisfy a new requirement. A checked terminal
transition stores the bounded decision. The parent journals that decision
under `run-outcome` for [ADR 49](0049-public-run-status-composes-owner-reads-and-admission-receipts.md).
